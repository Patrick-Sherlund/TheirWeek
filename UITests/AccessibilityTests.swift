import XCTest
import UIKit
import Vision

final class AccessibilityTests: XCTestCase {
    private func launchAtLargestSize(joinedFamily: Bool = false, november: Bool = false, eventSiblings: Bool = false,
                                     siblingStay: String? = nil, largestText: Bool = true, failFirstSwap: Bool = false,
                                     monthPickerTheme: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        let family = UUID()
        app.launchEnvironment["TW_TEST_RUN"] = family.uuidString
        app.launchEnvironment["TW_TEST_SKIP_SETUP"] = "1"
        if joinedFamily || (november && !eventSiblings) { app.launchEnvironment["TW_TEST_JOINED_FAMILY"] = "1" }
        if november { app.launchEnvironment["TW_TEST_CALENDAR_NOVEMBER"] = "1" }
        if eventSiblings { app.launchEnvironment["TW_TEST_EVENT_SIBLINGS"] = "1" }
        app.launchEnvironment["TW_TEST_SIBLING_STAY"] = siblingStay
        if siblingStay == "four-children" {
            app.launchEnvironment["TW_TEST_CALENDAR_NOW"] = "2026-11-25T18:00:00Z"
            app.launchEnvironment["TW_TEST_STAY_VIA_HANDOFF"] = "1"
        }
        if failFirstSwap { app.launchEnvironment["TW_TEST_FAIL_FIRST_SWAP"] = "1" }
        if largestText {
            app.launchArguments = ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue]
        }
        if let monthPickerTheme {
            app.launchEnvironment["TW_TEST_PENDING_SWAP"] = "month-picker"
            app.launchEnvironment["TW_TEST_CALENDAR_NOW"] = "2026-11-23T16:20:00Z"
            for discriminator: UInt8 in [1, 3] {
                var bytes = family.uuid
                bytes.15 ^= discriminator
                let key = "-appearance." + UUID(uuid: bytes).uuidString.lowercased()
                app.launchArguments += [key + ".mode", monthPickerTheme, key + ".light", "berry", key + ".dark", "iris"]
            }
        }
        app.launchCalendar()
        return app
    }

    private func reveal(_ control: XCUIElement, in surface: XCUIElement) {
        let start = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.78))
        let end = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42))
        for _ in 0..<8 where !control.exists || !control.isHittable {
            start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        XCTAssertTrue(control.exists && control.isHittable)
    }

    private func revealDayAction(_ button: XCUIElement, in app: XCUIApplication) {
        let list = app.scrollViews["calendar-day-content"]
        let screen = app.coordinate(withNormalizedOffset: .zero)
        for _ in 0..<12 {
            let viewport = list.frame.insetBy(dx: 1, dy: 8)
            let y = button.frame.midY
            if viewport.minY <= y && y <= viewport.maxY { break }
            let delta = max(70, min(abs(y - viewport.midY), viewport.height * 0.45))
            // End and pause inside the viewport. Avoid momentum flinging past a short action.
            let direction: CGFloat = y > viewport.maxY ? 1 : -1
            let start = screen.withOffset(CGVector(dx: viewport.minX + 3, dy: viewport.midY + direction * delta / 2))
            let end = screen.withOffset(CGVector(dx: viewport.minX + 3, dy: viewport.midY - direction * delta / 2))
            start.press(forDuration: 0, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.2)
        }
        XCTAssertTrue(button.isHittable, button.label)
    }

    private func revealAbovePinnedAction(_ element: XCUIElement, in scroll: XCUIElement, above action: XCUIElement,
                                         header: XCUIElement, app: XCUIApplication) {
        // At maximum text the pinned action can occupy several lines. Keep the drag inside the usable list.
        let top = max(header.frame.maxY, scroll.frame.minY) + 8
        let bottom = min(action.frame.minY - 16, scroll.frame.maxY)
        let midpoint = (top + bottom) / 2
        let coordinate = app.coordinate(withNormalizedOffset: .zero)
        for _ in 0..<20 {
            let y = element.frame.midY
            if top <= y && y <= bottom && element.isHittable { break }
            let direction: CGFloat = y > midpoint ? 1 : -1
            let distance = min((bottom - top) * 0.7, abs(y - midpoint))
            let x = scroll.frame.minX + 8
            let start = coordinate.withOffset(CGVector(dx: x, dy: midpoint + direction * distance / 2))
            let end = coordinate.withOffset(CGVector(dx: x, dy: midpoint - direction * distance / 2))
            start.press(forDuration: 0, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.15)
        }
        XCTAssertTrue(element.isHittable, element.label)
    }

    private func revealPickerControl(_ control: XCUIElement, in app: XCUIApplication) {
        revealAbovePinnedAction(control, in: app.scrollViews["swap-month-content"], above: app.buttons["swap-picker-done"],
                                header: app.buttons["swap-selection-close"], app: app)
    }

    private func tapPickerControl(_ control: XCUIElement, in app: XCUIApplication) {
        revealPickerControl(control, in: app)
        control.tap()
    }

    private func openReferencePicker(row: String, largestText: Bool, theme: String) -> XCUIApplication {
        let app = launchAtLargestSize(november: true, siblingStay: "pending-swaps", largestText: largestText,
                                      monthPickerTheme: theme)
        let day = app.buttons["calendar-day-2026-11-23"]
        reveal(day, in: app)
        day.tap()
        let adjust = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-adjust-'")).firstMatch
        revealDayAction(adjust, in: app)
        adjust.tap()
        app.buttons[row].tap()
        XCTAssertTrue(app.staticTexts["swap-month-title"].waitForExistence(timeout: 4))
        return app
    }

    private func capture(_ name: String, app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func visibleText(in element: XCUIElement) throws -> String {
        let image = try XCTUnwrap(element.screenshot().image.cgImage)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: " ").lowercased()
    }

    func testEachDecemberStayAndScopedAdjustmentAtMaximumTextOnSmallPhone() throws {
        let app = launchAtLargestSize(november: true, siblingStay: "december-ranges")
        let next = app.buttons["Next month"]
        reveal(next, in: app)
        next.tap()
        let date = app.buttons["calendar-day-2026-12-01"]
        reveal(date, in: app)
        date.tap()

        let title = app.staticTexts["calendar-day-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(app.dayStayHeadings.count, 1)
        let ranges = app.descendants(matching: .any).matching(identifier: "calendar-stay-dates")
        for (child, start, end) in [("Everett", "November 29", "December 1"), ("Julan", "December 1", "December 3")] {
            app.chooseStayChild(child)
            let heading = app.dayStayHeadings.firstMatch
            XCTAssertEqual(heading.label, "With Patrick, 3 nights")
            let strip = ranges.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", start, end)).firstMatch
            XCTAssertTrue(strip.exists)
            XCTAssertTrue((strip.value as? String ?? "").contains("Selected date: Tuesday, December 1, 2026"))
            let action = app.dayAdjustment(for: child)
            revealDayAction(action, in: app)
            XCTAssertGreaterThanOrEqual(action.frame.height, 44)
            capture(child + "'s stay adjustment at maximum text", app: app)
            action.tap()
            XCTAssertEqual(app.buttons["swap-children"].value as? String, child)
            app.buttons["swap-back"].tap()
            XCTAssertTrue(title.waitForExistence(timeout: 5))
        }
        try app.performAccessibilityAudit(for: .sufficientElementDescription)
        app.buttons["calendar-day-close"].tap()
        XCTAssertTrue(date.isSelected)
        XCTAssertEqual(app.buttons["calendar-child-picker"].value as? String, "All children")
    }

    func testWinterBreakEventFollowsTheEventsHeader() {
        let app = launchAtLargestSize(november: true, siblingStay: "december-day", largestText: false)
        app.openFamilySettings()
        app.buttons["Appearance"].tap()
        reveal(app.buttons["Dark"], in: app)
        app.buttons["Dark"].tap()
        app.tabBars.buttons["Calendar"].tap()
        app.buttons["Next month"].tap()
        app.buttons["calendar-day-2026-12-01"].tap()
        XCTAssertTrue(app.staticTexts["calendar-day-title"].waitForExistence(timeout: 5))
        let stays = app.dayStayHeadings
        XCTAssertEqual(stays.count, 1)
        let second = app.buttons["calendar-day-2026-12-02"]
        app.buttons["calendar-day-close"].tap()
        second.tap()
        app.chooseStayChild("Julio")
        XCTAssertTrue(app.dayStayHeadings.matching(NSPredicate(format: "label BEGINSWITH 'With Patrick,'")).firstMatch.waitForExistence(timeout: 5))
        let scheduledTransfers = app.weekHandoffLabelsRestoringDay(on: "2026-12-02")
        XCTAssertTrue(scheduledTransfers.contains { $0.contains("9:00") && $0.contains("Everett") && $0.contains("Alexis") }, scheduledTransfers.description)
        app.chooseStayChild("Julio")
        let winter = app.buttons["Winter Break, All day · All children, Edit event"]
        let add = app.buttons["calendar-day-add-event"]
        revealDayAction(add, in: app)
        revealDayAction(winter, in: app)
        XCTAssertLessThanOrEqual(add.frame.maxY, winter.frame.minY + 1)
        capture("December 2 pickup and Winter Break event below Events", app: app)
        winter.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.70)).tap()
        XCTAssertEqual(app.textFields["Event title"].value as? String, "Winter Break")
        app.buttons["calendar-event-back"].tap()
        app.buttons["calendar-day-close"].tap()
        XCTAssertTrue(second.isSelected)
    }

    func testLastWinterBreakEventRestoresScrollPositionAtLargestText() throws {
        let app = launchAtLargestSize(november: true, siblingStay: "december-day")
        reveal(app.buttons["Next month"], in: app)
        app.buttons["Next month"].tap()
        let date = app.buttons["calendar-day-2026-12-10"]
        reveal(date, in: app)
        date.tap()
        let title = app.staticTexts["calendar-day-title"]
        let winter = app.buttons["Winter Break, All day · All children, Edit event"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Winter concert, All day · All children, Edit event"].exists)
        let scroll = app.scrollViews["calendar-day-content"]
        XCTAssertTrue(scroll.exists)
        for _ in 0..<12 where !winter.isHittable || winter.frame.maxY > scroll.frame.maxY + 1 {
            scroll.swipeUp(velocity: .slow)
        }
        XCTAssertGreaterThanOrEqual(winter.frame.minY, title.frame.maxY)
        XCTAssertLessThanOrEqual(winter.frame.maxY, scroll.frame.maxY + 1)
        capture("Winter Break at the bottom of Day Details at maximum text", app: app)
        func stableRowOffset() -> CGFloat {
            // Sample after the swipe and sheet transition have finished animating.
            var previous: CGFloat?
            let settled = NSPredicate { _, _ in
                let offset = winter.frame.minY - title.frame.maxY
                defer { previous = offset }
                return previous.map { abs($0 - offset) < 0.5 } ?? false
            }
            let stable = XCTNSPredicateExpectation(predicate: settled, object: winter)
            XCTAssertEqual(XCTWaiter.wait(for: [stable], timeout: 5), .completed)
            return winter.frame.minY - title.frame.maxY
        }
        let rowOffset = stableRowOffset()
        let listWidth = scroll.frame.width
        winter.tap()
        XCTAssertTrue(app.navigationBars["Edit event"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["Event title"].value as? String, "Winter Break")
        app.buttons["calendar-event-back"].tap()
        XCTAssertTrue(winter.waitForExistence(timeout: 5))
        capture("Winter Break after returning from Edit event", app: app)
        XCTAssertEqual(stableRowOffset(), rowOffset, accuracy: 2)
        XCTAssertEqual(scroll.frame.width, listWidth, accuracy: 1)
        XCTAssertTrue(winter.isHittable)
        winter.tap()
        app.buttons["calendar-event-close"].tap()
        XCTAssertFalse(title.exists)
        XCTAssertTrue(date.isSelected)
        let picker = app.buttons["calendar-child-picker"]
        for _ in 0..<6 where !picker.exists || !picker.isHittable { app.swipeDown() }
        XCTAssertEqual(picker.value as? String, "All children")
    }

    func testCalendarControlsAtLargestTextSize() throws {
        let app = launchAtLargestSize()
        let next = app.buttons["Next month"]
        XCTAssertTrue(next.waitForExistence(timeout: 8))
        let current = Calendar.current.dateInterval(of: .month, for: Date.now)!.start
        let monthLabel = current.formatted(.dateTime.month(.wide).year())
        XCTAssertFalse(app.buttons["Today"].exists)
        XCTAssertGreaterThanOrEqual(next.frame.height, 44)
        XCTAssertGreaterThanOrEqual(next.frame.width, 44)
        XCTAssertTrue(app.staticTexts[monthLabel].exists)
        next.tap()
        app.buttons["Previous month"].tap()
        XCTAssertTrue(app.staticTexts[monthLabel].exists)
        let first = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "calendar-day-")).firstMatch
        reveal(first, in: app)
        first.tap()
        let setup = app.buttons["Finish schedule setup"]
        reveal(setup, in: app)
        setup.tap()
        XCTAssertTrue(app.staticTexts["Custody schedule"].waitForExistence(timeout: 5))
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .textClipped])
        let closeDay = app.buttons["calendar-day-close"]
        XCTAssertFalse(closeDay.exists && closeDay.isHittable)
        app.buttons["Close"].tap()
        closeDay.tap()
        XCTAssertTrue(app.buttons["Next month"].exists)
    }

    func testNovemberCalendarAtLargestTextSize() throws {
        let app = launchAtLargestSize(november: true)
        app.buttons["calendar-child-picker"].tap()
        app.buttons["Everett"].tap()
        let heading = app.staticTexts["November 2026"]
        XCTAssertTrue(heading.waitForExistence(timeout: 8))
        capture("November calendar at largest text – first week", app: app)
        let friday = app.buttons["calendar-day-2026-11-27"]
        let capsule = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@",
                                                                          "calendar-break-2026-11-25-2026-11-27-")).firstMatch
        reveal(capsule, in: app)
        let tabBar = app.tabBars.firstMatch
        for _ in 0..<3 where capsule.frame.maxY > tabBar.frame.minY {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.70))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.48))
            start.press(forDuration: 0, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.25)
        }
        XCTAssertLessThanOrEqual(capsule.frame.maxY, tabBar.frame.minY + 1)
        // The entire final calendar week and capsule must fit horizontally.
        let wednesday = app.buttons["calendar-day-2026-11-25"]
        let saturday = app.buttons["calendar-day-2026-11-28"]
        XCTAssertGreaterThanOrEqual(wednesday.frame.minX, 0)
        XCTAssertLessThanOrEqual(saturday.frame.maxX, app.frame.maxX)
        XCTAssertGreaterThanOrEqual(friday.frame.height, 44)
        XCTAssertTrue(friday.label.contains("Dad"))
        XCTAssertTrue(friday.label.contains("Thanksgiving recess"))
        XCTAssertEqual(capsule.label, "Thanksgiving recess")
        XCTAssertTrue((capsule.value as? String)?.contains("Everett") == true)
        XCTAssertEqual(capsule.frame.minX, wednesday.frame.minX, accuracy: 2)
        XCTAssertEqual(capsule.frame.maxX, friday.frame.maxX, accuracy: 2)
        let range = try XCTUnwrap(capsule.screenshot().image.cgImage)
        let text = VNRecognizeTextRequest()
        text.recognitionLevel = .accurate
        try VNImageRequestHandler(cgImage: range).perform([text])
        let words = (text.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined().lowercased()
        XCTAssertTrue(words.filter { $0.isLetter }.contains("thanksgivingrecess"), words)
        capture("November calendar at largest text – school break", app: app)
        try app.performAccessibilityAudit(for: .sufficientElementDescription)
        friday.tap()
        let title = app.staticTexts["calendar-day-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.label, "Friday, November 27, 2026")
        let stay = app.dayStayHeadings.firstMatch
        reveal(stay, in: app)
        XCTAssertTrue(stay.label.contains("Dad"), stay.label)
        try app.performAccessibilityAudit(for: .sufficientElementDescription)
    }

    func testEventInputsAtLargestSize() throws {
        let app = launchAtLargestSize(eventSiblings: true)
        app.buttons["Add event"].tap()
        let field = app.textFields["Event title"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        field.typeText("Art class")
        XCTAssertEqual(field.label, "Event title")
        XCTAssertEqual(field.value as? String, "Art class")
        capture("Event title while typing at largest size", app: app)
        app.keyboards.buttons["Done"].tap()
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
                                                  object: app.keyboards.firstMatch)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 4), .completed)
        XCTAssertEqual(field.value as? String, "Art class")

        // Drag the form along its leading margin, clear of the date and time controls.
        let form = app.scrollViews["calendar-event-form"]
        XCTAssertTrue(form.exists)
        let bottom = form.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.84))
        let top = form.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.30))
        func revealInForm(_ element: XCUIElement, scrollingTowardTop: Bool = false) {
            let visibleTop = app.navigationBars["New event"].frame.maxY
            let visibleBottom = app.buttons["calendar-event-save"].frame.minY
            for _ in 0..<7 {
                if element.exists, element.isHittable, element.frame.minY >= visibleTop,
                   element.frame.maxY <= visibleBottom { break }
                let moveDown = element.exists ? element.frame.minY < visibleTop : scrollingTowardTop
                let from = moveDown ? top : bottom
                let to = moveDown ? bottom : top
                from.press(forDuration: 0.08, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.05)
            }
            XCTAssertTrue(element.exists && element.isHittable, element.debugDescription)
        }

        let allDay = app.switches["All day"].firstMatch
        revealInForm(allDay)
        XCTAssertEqual(allDay.value as? String, "0")
        let startDate = app.buttons["event-date-Starts"]
        let starts = app.buttons["event-time-Starts"]
        let endDate = app.buttons["event-date-Ends"]
        let ends = app.buttons["event-time-Ends"]
        var values = [String: String]()
        for (button, label) in [(startDate, "Start date"), (starts, "Start time"), (endDate, "End date"), (ends, "End time")] {
            revealInForm(button)
            XCTAssertEqual(button.label, label)
            let displayed = try XCTUnwrap(button.value as? String)
            XCTAssertFalse(displayed.isEmpty)
            values[label] = displayed
            XCTAssertGreaterThanOrEqual(button.frame.height, 44)
        }
        XCTAssertEqual(values["Start date"], values["End date"])
        let startTime = try XCTUnwrap(values["Start time"])
        let endTime = try XCTUnwrap(values["End time"])
        XCTAssertTrue(startTime.contains("3:00") || startTime.contains("15:00"), startTime)
        XCTAssertTrue(endTime.contains("4:00") || endTime.contains("16:00"), endTime)
        capture("Event times at largest size", app: app)
        revealInForm(startDate, scrollingTowardTop: true)
        startDate.tap()
        let rangeStart = app.buttons["event-range-start"]
        XCTAssertTrue(rangeStart.waitForExistence(timeout: 5))
        XCTAssertTrue(rangeStart.isSelected)
        XCTAssertEqual(app.staticTexts["event-range-count"].label, "1 calendar date")
        app.buttons["event-picker-cancel"].tap()
        revealInForm(ends)
        ends.tap()
        let wheel = app.pickerWheels.firstMatch
        XCTAssertTrue(wheel.waitForExistence(timeout: 5))
        let timeContext = app.staticTexts["event-time-context"]
        XCTAssertTrue(timeContext.exists)
        XCTAssertFalse(ends.isHittable)
        capture("End time wheel at largest size", app: app)
        func lettersAndDigits(_ text: String) -> String {
            text.lowercased().filter { $0.isLetter || $0.isNumber }
        }
        let renderedContext = lettersAndDigits(try visibleText(in: timeContext))
        let fullContext = lettersAndDigits(timeContext.label)
        XCTAssertEqual(renderedContext, fullContext)
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .textClipped]) { issue in
            // Some runtimes flag this wrapping date even at maximum text with every glyph visible.
            // Accept only that specific finding after reading the complete rendered date above.
            if issue.auditType == .textClipped, issue.element?.identifier == "event-time-context", renderedContext == fullContext {
                let note = XCTAttachment(string: "The simulator flagged the wrapped date. OCR read the complete context: " + renderedContext)
                note.lifetime = .keepAlways
                self.add(note)
                return true
            }
            return false
        }
        let startHour = app.pickerWheels.count == 3 ? "3" : "15"
        wheel.adjust(toPickerWheelValue: startHour)
        let timeDone = app.buttons["event-time-done"]
        XCTAssertTrue(app.frame.contains(timeDone.frame), timeDone.debugDescription)
        timeDone.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap()
        let validation = app.staticTexts["event-interval-error"]
        revealInForm(validation)
        XCTAssertEqual(validation.label, "The event must end after it starts.")
        XCTAssertFalse(app.buttons["Save"].isEnabled)
        revealInForm(ends, scrollingTowardTop: true)
        XCTAssertEqual(ends.value as? String, startTime)
        ends.tap()
        XCTAssertTrue(wheel.waitForExistence(timeout: 5))
        wheel.adjust(toPickerWheelValue: app.pickerWheels.count == 3 ? "4" : "16")
        timeDone.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap()
        XCTAssertFalse(validation.exists)
        XCTAssertTrue(app.buttons["Save"].isEnabled)
        let children = app.buttons["event-children"]
        revealInForm(children)
        XCTAssertEqual(children.value as? String, "All children")
        children.tap()
        XCTAssertTrue(app.staticTexts["Children"].waitForExistence(timeout: 5))
        let selectAll = app.buttons["Select all"]
        let done = app.buttons["Done"]
        XCTAssertGreaterThanOrEqual(selectAll.frame.height, 44)
        XCTAssertGreaterThanOrEqual(done.frame.height, 44)
        for name in ["Everett", "Avery", "Riley"] { XCTAssertTrue(app.buttons[name].isSelected, name) }
        let riley = app.buttons["Riley"]
        riley.tap()
        XCTAssertFalse(riley.isSelected)
        capture("Children picker at largest text in light mode", app: app)
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .textClipped])
        done.tap()
        XCTAssertTrue(app.buttons["Save"].isEnabled)
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .textClipped])

        revealInForm(allDay, scrollingTowardTop: true)
        allDay.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(allDay.value as? String, "1")
        for button in [starts, ends, startDate, endDate] { XCTAssertFalse(button.exists) }
        let dates = app.buttons["event-dates"]
        revealInForm(dates)
        XCTAssertEqual(dates.label, "Dates")
        XCTAssertGreaterThanOrEqual(dates.frame.height, 44)
        XCTAssertFalse((dates.value as? String ?? "").isEmpty)
        dates.tap()
        XCTAssertTrue(app.staticTexts["Dates"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        let calendar = app.descendants(matching: .any)["event-range-calendar"].firstMatch
        XCTAssertTrue(calendar.exists)
        func dayButton(_ number: Int) -> XCUIElement {
            let suffix = String(format: "-%02d", number)
            return calendar.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'event-range-day-' AND identifier ENDSWITH %@", suffix)).firstMatch
        }
        let startControl = app.buttons["event-range-start"]
        let endControl = app.buttons["event-range-end"]
        let rangeDone = app.buttons["event-range-done"]
        XCTAssertTrue(startControl.isSelected)
        XCTAssertFalse(endControl.isSelected)
        XCTAssertEqual(app.staticTexts["event-range-count"].label, "1 day")
        let dateScroll = app.scrollViews.containing(.button, identifier: "event-range-start").firstMatch
        func selectDay(_ button: XCUIElement) {
            let top = max(dateScroll.frame.minY, app.buttons["event-picker-cancel"].frame.maxY) + 8
            let bottom = min(rangeDone.frame.minY, dateScroll.frame.maxY) - 8
            let center = (top + bottom) / 2
            let leftEdge = app.coordinate(withNormalizedOffset: .zero)
            for _ in 0..<12 {
                let y = button.frame.midY
                if top < y && y < bottom && button.isHittable { break }
                let delta = min(abs(y - center), (bottom - top) / 2)
                let direction: CGFloat = y > center ? 1 : -1
                let from = leftEdge.withOffset(.init(dx: dateScroll.frame.minX + 8, dy: center + direction * delta / 2))
                let to = leftEdge.withOffset(.init(dx: dateScroll.frame.minX + 8, dy: center - direction * delta / 2))
                from.press(forDuration: 0.08, thenDragTo: to, withVelocity: .fast, thenHoldForDuration: 0.15)
            }
            XCTAssertGreaterThan(button.frame.midY, top)
            XCTAssertLessThan(button.frame.midY, bottom)
            button.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap()
        }
        let fifth = dayButton(5)
        selectDay(fifth)
        XCTAssertTrue(fifth.isSelected, startControl.debugDescription)
        XCTAssertTrue(endControl.isSelected)
        XCTAssertFalse(startControl.isSelected)
        let fifteenth = dayButton(15)
        selectDay(fifteenth)
        XCTAssertTrue(fifteenth.isSelected, endControl.debugDescription)
        XCTAssertEqual(dayButton(6).value as? String, "In event range")
        XCTAssertEqual(dayButton(16).value as? String, "Outside event range")
        XCTAssertEqual(app.staticTexts["event-range-count"].label, "11 days")
        XCTAssertEqual(app.buttons.matching(identifier: "event-range-done").count, 1)
        XCTAssertTrue(app.frame.contains(rangeDone.frame), rangeDone.debugDescription)
        capture("Custody calendar event range at largest text", app: app)
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .textClipped])
        rangeDone.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap()
        revealInForm(dates)
        XCTAssertTrue((dates.value as? String ?? "").contains("15"), dates.debugDescription)
        capture("All-day Dates row at largest text", app: app)
        let closure = app.switches["School closure"].firstMatch
        revealInForm(closure)
        closure.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(closure.value as? String, "1")
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .textClipped]) { issue in
            if let element = issue.element {
                print("Event form accessibility issue", issue.compactDescription, element.identifier, element.label)
            }
            return false
        }
        revealInForm(children)
        children.tap()
        XCTAssertTrue(app.buttons["Everett"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Everett"].isSelected)
        XCTAssertTrue(app.buttons["Avery"].isSelected)
        XCTAssertFalse(riley.isSelected)
        done.tap()
        app.buttons["Cancel"].tap()
    }

    @MainActor
    func testDayEventAndEditOptionsAtLargestSize() throws {
        let app = launchAtLargestSize(november: true)
        app.buttons["calendar-child-picker"].tap()
        app.buttons["Everett"].tap()
        let date = app.buttons["calendar-day-2026-11-26"]
        reveal(date, in: app)
        date.tap()

        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-event-' AND label BEGINSWITH 'Thanksgiving recess'")).firstMatch
        let stay = app.dayStayHeadings.firstMatch
        let list = app.scrollViews["calendar-day-content"]
        XCTAssertTrue(stay.waitForExistence(timeout: 5))
        for _ in 0..<3 where !row.exists || !row.isHittable || row.frame.maxY > list.frame.maxY {
            list.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(row.isHittable)
        XCTAssertEqual(row.label, "Thanksgiving recess, All day · Everett, Edit event")
        XCTAssertEqual(row.frame.width, list.frame.width, accuracy: 2)
        XCTAssertGreaterThanOrEqual(row.frame.height, 44)
        XCTAssertGreaterThanOrEqual(row.frame.minY, list.frame.minY - 1)
        XCTAssertGreaterThanOrEqual(row.frame.minY, app.buttons["calendar-day-add-event"].frame.maxY)
        capture("Day details event row at largest text", app: app)
        try app.performAccessibilityAudit(for: .sufficientElementDescription)

        #if compiler(>=6.4)
        if #available(iOS 27, *) {
            let voiceOver = XCUIDevice.shared.voiceOverService
            let restore = !voiceOver.isEnabled
            if restore { try voiceOver.enable() }
            defer { if restore { do { try voiceOver.disable() } catch { XCTFail(error.localizedDescription) } } }
            var spoken = ""
            for _ in 0..<65 {
                spoken = try voiceOver.moveForward().utterance
                if spoken.localizedCaseInsensitiveContains("Thanksgiving recess") && spoken.localizedCaseInsensitiveContains("All day") { break }
            }
            XCTAssertTrue(spoken.localizedCaseInsensitiveContains("Everett"), spoken)
            XCTAssertTrue(spoken.localizedCaseInsensitiveContains("Edit event"), spoken)
            XCTAssertTrue(spoken.localizedCaseInsensitiveContains("button"), spoken)
            let speech = XCTAttachment(string: spoken)
            speech.name = "VoiceOver announcement for the saved event"
            speech.lifetime = .keepAlways
            add(speech)
        }
        #endif

        row.tap()
        let editor = app.navigationBars["Edit event"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        let title = app.textFields["Event title"]
        XCTAssertEqual(title.value as? String, "Thanksgiving recess")
        let renderedTitle = try visibleText(in: title).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        XCTAssertEqual(renderedTitle, "thanksgiving recess")
        title.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        keyboard.buttons["Done"].tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        XCTAssertEqual(title.value as? String, "Thanksgiving recess")
        let form = app.scrollViews["calendar-event-form"]
        func show(_ control: XCUIElement) {
            let top = form.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.3))
            let bottom = form.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.84))
            for _ in 0..<6 where !control.exists || !control.isHittable || control.frame.maxY > form.frame.maxY - 4 {
                bottom.press(forDuration: 0.08, thenDragTo: top, withVelocity: .slow, thenHoldForDuration: 0.05)
            }
            XCTAssertTrue(control.isHittable, control.debugDescription)
        }
        let more = form.buttons["More options"]
        let delete = form.buttons["Delete event"]
        show(more)
        XCTAssertFalse(delete.exists)
        XCTAssertGreaterThanOrEqual(more.frame.height, 44)
        more.tap()
        let category = form.buttons["event-category"]
        show(category)
        XCTAssertEqual(category.value as? String, "School closure")
        capture("Full calendar assignment at largest text", app: app)
        category.tap()
        app.buttons["Other"].tap()
        XCTAssertEqual(category.value as? String, "Other")
        category.tap()
        app.buttons["School closure"].tap()
        XCTAssertEqual(category.value as? String, "School closure")
        let repeatWeekly = form.switches["Repeat weekly"]
        show(repeatWeekly)
        XCTAssertEqual(repeatWeekly.value as? String, "0")
        repeatWeekly.tap()
        XCTAssertEqual(repeatWeekly.value as? String, "1")
        let export = form.buttons["Add to device calendar"]
        show(export)
        show(delete)
        XCTAssertGreaterThan(delete.frame.midY, export.frame.midY)
        capture("Expanded event options at largest text", app: app)
        delete.tap()
        let confirmation = app.sheets["Delete this event?"]
        XCTAssertTrue(confirmation.buttons["Delete event"].waitForExistence(timeout: 5))
        if confirmation.buttons["Cancel"].exists {
            confirmation.buttons["Cancel"].tap()
        } else {
            // On compact iOS 27 sheets, the native confirmation is an anchored popover.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5)).tap()
        }
        XCTAssertFalse(confirmation.exists)
        XCTAssertTrue(delete.isHittable)
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .textClipped]) { issue in
            // Some runtimes report the native switch label even when its full text is drawn.
            if issue.auditType == .textClipped, let label = issue.element, label.label == "All day",
               (try? self.visibleText(in: label)) == "all day" {
                let note = XCTAttachment(string: "The simulator flagged All day. OCR verified the complete switch label.")
                note.name = "Verified All day switch label"
                note.lifetime = .keepAlways
                self.add(note)
                return true
            }
            return false
        }
        editor.buttons["calendar-event-back"].tap()
        XCTAssertTrue(app.staticTexts["calendar-day-title"].waitForExistence(timeout: 4))
        XCTAssertTrue(row.exists)
    }

    func testCustomRotationInputsAtLargestSize() throws {
        let app = launchAtLargestSize()
        let setup = app.buttons["Finish schedule setup"]
        XCTAssertTrue(app.buttons["Next month"].waitForExistence(timeout: 8))
        let first = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "calendar-day-")).firstMatch
        reveal(first, in: app)
        first.tap()
        reveal(setup, in: app)
        setup.tap()
        let pattern = app.buttons["schedule-pattern"]
        XCTAssertTrue(pattern.waitForExistence(timeout: 5))
        reveal(pattern, in: app)
        pattern.tap()
        let custom = app.buttons["Custom"]
        let options = app.scrollViews["schedule-options-content"]
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        for _ in 0..<5 where !custom.isHittable { options.swipeUp() }
        custom.tap()
        let stepper = app.steppers["custody-block-1-days"]
        let plus = stepper.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "increment")).firstMatch
        for _ in 0..<5 where !plus.isHittable { options.swipeUp() }
        XCTAssertTrue(plus.isHittable)
        XCTAssertTrue(stepper.label.localizedCaseInsensitiveContains("Days in block 1"), stepper.label)
        XCTAssertEqual(stepper.value as? String, "3")
        plus.tap()
        XCTAssertEqual(stepper.value as? String, "4")
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .textClipped])
        capture("Custom rotation at largest size", app: app)
    }

    func testChangeRequestNoteAtLargestSize() throws {
        let app = launchAtLargestSize(joinedFamily: true)
        XCTAssertTrue(app.buttons["Next month"].waitForExistence(timeout: 8))
        let assigned = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND NOT label CONTAINS %@", "calendar-day-", "Unscheduled")).firstMatch
        reveal(assigned, in: app)
        assigned.tap()
        let stay = app.dayStayHeadings.firstMatch
        let request = app.dayAdjustment()
        revealDayAction(request, in: app)
        request.tap()
        let note = app.descendants(matching: .any)["change-request-note"].firstMatch
        reveal(note, in: app)
        note.tap()
        note.typeText("School pickup")
        XCTAssertEqual(note.label, "Note (optional)")
        XCTAssertEqual(note.value as? String, "School pickup")
        let done = app.buttons["change-note-done"]
        XCTAssertLessThanOrEqual(note.frame.maxY, done.frame.minY + 1)
        XCTAssertLessThanOrEqual(done.frame.maxY, app.keyboards.firstMatch.frame.minY + 1)
        capture("Change request note while typing at largest size", app: app)
        done.tap()
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .textClipped])
        app.buttons["Back"].tap()
        XCTAssertTrue(stay.waitForExistence(timeout: 5))
        app.buttons["Close"].tap()
        XCTAssertTrue(app.navigationBars["Calendar"].waitForExistence(timeout: 5))
    }

    func testFourChildStayShowsEveryNameAndOpensTheirSwapAtLargestText() throws {
        let app = launchAtLargestSize(november: true, siblingStay: "four-children")
        let night = app.buttons["calendar-day-2026-11-25"]
        reveal(night, in: app)
        night.tap()
        let names = ["Everett", "Elijah", "Jordon", "Julio"]
        let stay = app.dayStayHeadings.firstMatch
        let direct = app.dayAdjustment(for: names.formatted(.list(type: .and)))
        XCTAssertTrue(stay.waitForExistence(timeout: 5))
        revealDayAction(direct, in: app)
        XCTAssertGreaterThanOrEqual(direct.frame.height, 44)
        direct.tap()
        let directBack = app.buttons["swap-back"]
        XCTAssertTrue(directBack.waitForExistence(timeout: 5))
        XCTAssertEqual(directBack.label, "Back to Day")
        XCTAssertEqual(app.buttons["swap-children"].value as? String, "All children")
        directBack.tap()
        revealDayAction(stay, in: app)
        capture("November 25 Day stay actions at maximum text", app: app)
        app.openWeeklyHandoff(on: "2026-11-25")

        let header = app.navigationBars["Stay details"]
        XCTAssertTrue(header.waitForExistence(timeout: 5))
        let children = app.descendants(matching: .any)["calendar-stay-child"].firstMatch
        let namesList = "For " + names.formatted(.list(type: .and))
        XCTAssertEqual(children.label, "2 nights with Patrick")
        XCTAssertEqual(children.value as? String, namesList)
        let scroll = app.scrollViews["calendar-stay-content"]
        let viewport = scroll.frame
        let top = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.34))
        let bottom = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.53))
        let adjust = app.buttons["calendar-stay-adjust"]
        // The large heading and four names can exceed the visible height above the pinned action.
        // Read the actual viewport as a parent scrolls so a truncated name cannot pass via its VoiceOver value.
        var rendered = try visibleText(in: scroll)
        for _ in 0..<6 where !names.allSatisfy({ rendered.contains($0.lowercased()) }) {
            bottom.press(forDuration: 0.1, thenDragTo: top, withVelocity: .slow, thenHoldForDuration: 0.1)
            rendered += " " + (try visibleText(in: scroll))
        }
        for name in names { XCTAssertTrue(rendered.contains(name.lowercased()), rendered) }
        capture("Four complete names on iPhone SE at largest text", app: app)
        try app.performAccessibilityAudit(for: .sufficientElementDescription)

        let departure = app.descendants(matching: .any)["stay-pickup-2026-11-27"].firstMatch
        reveal(departure, in: scroll)
        for _ in 0..<3 where departure.frame.maxY > viewport.maxY + 1 {
            scroll.swipeUp(velocity: .slow)
        }
        XCTAssertLessThanOrEqual(departure.frame.maxY, viewport.maxY + 1)
        XCTAssertEqual(departure.label.replacingOccurrences(of: "\u{202F}", with: " "),
                       "Alexis picks up on Fri, Nov 27 at 9:00 AM")
        reveal(adjust, in: app)
        XCTAssertGreaterThanOrEqual(adjust.frame.height, 44)
        XCTAssertGreaterThan(adjust.frame.width, app.frame.width * 0.8)
        XCTAssertLessThanOrEqual(adjust.frame.maxY, app.frame.maxY)
        capture("Four-child stay adjustment on iPhone SE at largest text", app: app)
        adjust.tap()
        let swap = app.navigationBars["Adjust schedule"]
        XCTAssertTrue(swap.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["swap-request-type"].exists)
        let selection = app.buttons["swap-children"]
        XCTAssertEqual(selection.value as? String, "All children")
        XCTAssertFalse(app.buttons["swap-primary"].isEnabled)
        selection.tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 5))
        for name in names {
            let row = app.buttons[name]
            reveal(row, in: app)
            XCTAssertTrue(row.isSelected, name)
        }
        app.buttons["Done"].tap()
        swap.buttons["swap-back"].tap()
        XCTAssertTrue(header.waitForExistence(timeout: 4))
        XCTAssertEqual(children.value as? String, namesList)
    }

    func testSwapNightPickersReturnToTheirComposerAtMaximumText() {
        continueAfterFailure = false
        let app = launchAtLargestSize(november: true, siblingStay: "swap-week")
        app.buttons["calendar-child-picker"].tap()
        app.buttons["Everett"].tap()
        let date = app.buttons["calendar-day-2026-11-23"]
        reveal(date, in: app)
        date.tap()

        let sheet = app.navigationBars["Adjust schedule"]
        let send = app.buttons["swap-primary"]
        let day = app.staticTexts["calendar-day-title"]
        let sides = [
            ("swap-giving", "Nights for Mom", "Select from Dad’s nights.", "2026-11-23", "Nov 23"),
            ("swap-taking", "Nights for Dad", "Select from Mom’s nights.", "2026-11-25", "Nov 25")
        ]
        for fromWeek in [false, true] {
            if fromWeek {
                app.buttons["calendar-day-close"].tap()
                app.buttons["calendar-mode-week"].tap()
                let monday = app.buttons["week-heading-2026-11-23"]
                reveal(monday, in: app)
                monday.tap()
            }
            let adjust = app.dayAdjustment(for: "Everett")
            revealDayAction(adjust, in: app)
            adjust.tap()
            XCTAssertTrue(sheet.waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts["Nights to swap"].exists)
            let headerY = sheet.frame.minY
            let footerY = send.frame.minY
            XCTAssertFalse(send.isEnabled)

            for choose in [false, true] {
                for (rowID, title, instruction, nightKey, dateLabel) in sides {
                    let row = app.buttons[rowID]
                    XCTAssertEqual(row.label, title)
                    XCTAssertEqual(row.value as? String, "No nights selected")
                    row.tap()
                    let pickerBack = app.buttons["swap-selection-back"]
                    XCTAssertTrue(pickerBack.waitForExistence(timeout: 4))
                    XCTAssertEqual(app.staticTexts["swap-picker-title"].label, title)
                    XCTAssertTrue(app.staticTexts[instruction].exists)
                    let next = app.buttons["swap-picker-done"]
                    XCTAssertTrue(next.isHittable)
                    XCTAssertFalse(next.isEnabled)
                    if choose {
                        let night = app.buttons["swap-night-" + nightKey]
                        tapPickerControl(night, in: app)
                        XCTAssertTrue(night.isSelected)
                        XCTAssertTrue(next.isEnabled && next.isHittable)
                    }
                    pickerBack.tap()
                    XCTAssertTrue(sheet.waitForExistence(timeout: 4))
                    XCTAssertEqual(sheet.frame.minY, headerY, accuracy: 2)
                    XCTAssertEqual(send.frame.minY, footerY, accuracy: 2)
                    XCTAssertTrue(send.isHittable)
                    XCTAssertEqual(app.buttons["swap-request-type"].value as? String, "Swap days")
                    XCTAssertEqual(app.buttons["swap-children"].value as? String, "Everett")
                    XCTAssertEqual(row.label, title)
                    XCTAssertEqual(row.value as? String, choose ? dateLabel : "No nights selected")
                }
            }
            XCTAssertTrue(send.isEnabled)
            capture("Selected swap nights at maximum text", app: app)
            app.buttons["swap-back"].tap()
            XCTAssertTrue(day.waitForExistence(timeout: 4))
        }
        app.buttons["calendar-day-close"].tap()
        app.buttons["calendar-mode-month"].tap()
        XCTAssertTrue(date.isSelected)
    }

    func testDisconnectedSwapShowsOneConnectionHintAndBothDirectionsAtLargestText() throws {
        let app = launchAtLargestSize(november: true, eventSiblings: true, siblingStay: "pine-hill")
        let childFilter = app.buttons["calendar-child-picker"]
        childFilter.tap()
        app.buttons["Everett"].tap()
        app.buttons["Next month"].tap()
        let date = app.buttons["calendar-day-2026-12-01"]
        reveal(date, in: app)
        date.tap()
        let stay = app.dayStayHeadings.firstMatch
        XCTAssertTrue(stay.exists)
        let adjustment = app.dayAdjustment()
        revealDayAction(adjustment, in: app)
        adjustment.tap()

        let sheet = app.navigationBars["Adjust schedule"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["swap-request-type"].label, "Request type")
        let send = app.buttons["swap-primary"]
        XCTAssertFalse(send.isEnabled)
        capture("Disconnected request type at maximum text size", app: app)
        let cover = app.buttons["swap-giving"]
        let returns = app.buttons["swap-taking"]
        XCTAssertTrue(app.staticTexts["Nights to swap"].exists)
        for (row, title, instruction, countLabel) in [
            (cover, "Nights for Alexis", "Select from Parent’s nights.", "0 cover nights selected"),
            (returns, "Nights for Parent", "Select from Alexis’s nights.", "0 return nights selected")
        ] {
            XCTAssertEqual(row.label, title)
            XCTAssertEqual(row.value as? String, "No nights selected")
            XCTAssertGreaterThanOrEqual(row.frame.height, 44)
            row.tap()
            let heading = app.staticTexts["swap-picker-title"]
            XCTAssertTrue(heading.waitForExistence(timeout: 4))
            XCTAssertEqual(heading.label, title)
            XCTAssertTrue(app.staticTexts[instruction].exists)
            let selectedCount = app.staticTexts["swap-selected-count"]
            let done = app.buttons["swap-picker-done"]
            revealPickerControl(selectedCount, in: app)
            XCTAssertTrue(selectedCount.isHittable)
            XCTAssertEqual(selectedCount.label, countLabel)
            XCTAssertFalse(app.staticTexts["swap-cover-count"].exists)
            XCTAssertTrue(try visibleText(in: selectedCount).contains("selected"))
            XCTAssertFalse(app.buttons["swap-selected-count"].exists)
            XCTAssertTrue(done.isHittable)
            XCTAssertFalse(done.isEnabled)
            capture("\(title) picker at maximum text size", app: app)
            app.buttons["swap-selection-back"].tap()
            XCTAssertTrue(sheet.waitForExistence(timeout: 4))
        }

        let connection = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Connect a co-parent to send a swap request"))
        XCTAssertEqual(connection.count, 1)
        if !connection.firstMatch.isHittable { connection.firstMatch.tap() }
        XCTAssertTrue(connection.firstMatch.isHittable)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "The schedule changes when")).firstMatch.exists)
        XCTAssertTrue(send.isHittable)
        XCTAssertFalse(send.isEnabled)
        capture("Disconnected swap at maximum text size", app: app)
        sheet.buttons["swap-close"].tap()
        XCTAssertTrue(date.isSelected)
        for _ in 0..<6 where !childFilter.exists || !childFilter.isHittable { app.swipeDown() }
        XCTAssertEqual(childFilter.value as? String, "Everett")
    }

    func testSiblingPickupsAndAdjustmentAtLargestText() throws {
        let app = launchAtLargestSize(november: true, siblingStay: "different-pickups")
        let night = app.buttons["calendar-day-2026-11-07"]
        reveal(night, in: app)
        night.tap()
        let heading = app.dayStayHeadings.firstMatch
        XCTAssertEqual(app.dayStayHeadings.count, 1)
        XCTAssertEqual(heading.value as? String, "For Everett and Avery")
        let shared = app.dayAdjustment(for: "Everett and Avery")
        revealDayAction(shared, in: app)
        shared.tap()
        XCTAssertEqual(app.buttons["swap-children"].value as? String, "Everett, Avery")
        app.buttons["swap-back"].tap()
        app.buttons["calendar-day-close"].tap()

        // The same overnights have two recorded pickup times. Check each child's
        // future and past handoff in its own filtered standalone receipt.
        for (child, time, location) in [("Everett", "8:00", "Mom’s home"), ("Avery", "8:30", "School office")] {
            let filter = app.buttons["calendar-child-picker"]
            for _ in 0..<6 where !filter.isHittable { app.swipeDown() }
            filter.tap()
            app.buttons[child].tap()
            reveal(night, in: app)
            night.tap()
            app.openWeeklyHandoffFromDay(on: "2026-11-04")
            let arrival = app.descendants(matching: .any)["stay-pickup-2026-11-04"].firstMatch
            let departure = app.descendants(matching: .any)["stay-pickup-2026-11-12"].firstMatch
            XCTAssertTrue(arrival.label.contains("Driver not set") && arrival.label.contains(time) && arrival.label.contains(location), arrival.label)
            XCTAssertTrue(departure.label.contains("Driver not set") && departure.label.contains("Dad’s home"), departure.label)
            app.buttons["calendar-stay-adjust"].tap()
            XCTAssertEqual(app.buttons["swap-children"].value as? String, child)
            app.buttons["swap-back"].tap()
            app.buttons["calendar-stay-close"].tap()
            app.buttons["calendar-mode-month"].tap()
        }
    }
    func testCompactMonthPickerAtMaximumTextKeepsEachNightInspectableInBothThemes() throws {
        continueAfterFailure = false
        for theme in ["Dark", "Light"] {
            let app = openReferencePicker(row: "swap-giving", largestText: true, theme: theme)
            let forward = app.buttons["swap-picker-done"]
            XCTAssertTrue(forward.isHittable)
            XCTAssertFalse(forward.isEnabled)
            let friday = app.buttons["swap-night-2026-11-27"]
            let saturday = app.buttons["swap-night-2026-11-28"]
            revealPickerControl(friday, in: app)
            let today = app.buttons["swap-night-2026-11-23"]
            let todayText = try visibleText(in: today)
            XCTAssertTrue(todayText.contains("today"), todayText)
            XCTAssertTrue(today.label.contains("Today") && today.label.contains("November 23"), today.label)
            XCTAssertFalse(friday.label.contains("Today"))
            XCTAssertGreaterThanOrEqual(friday.frame.height, 44)
            XCTAssertEqual(friday.frame.width, saturday.frame.width, accuracy: 1)
            XCTAssertEqual(friday.frame.maxX, saturday.frame.minX, accuracy: 1)
            XCTAssertEqual(friday.frame.midY, saturday.frame.midY, accuracy: 1)
            tapPickerControl(friday, in: app)
            XCTAssertTrue(friday.isSelected)
            XCTAssertFalse(saturday.isSelected)
            XCTAssertTrue(forward.isHittable && forward.isEnabled)
            capture("Picker on compact phone at maximum text - " + theme, app: app)
            let pending = app.buttons["swap-night-2026-11-24"]
            revealPickerControl(pending, in: app)
            let previousDateFrame = pending.frame
            let previousActionFrame = forward.frame
            pending.tap()
            let explanation = app.staticTexts["swap-month-inspection-reason"]
            XCTAssertEqual(explanation.label, "A swap is pending for this night.")
            let request = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'swap-inspected-request-'")).firstMatch
            let dismiss = app.buttons["swap-unavailable-dismiss"]
            capture("Unavailable night above action at maximum text - " + theme, app: app)
            XCTAssertTrue(request.isHittable, "View request at \(request.frame), above action at \(forward.frame).")
            XCTAssertTrue(dismiss.isHittable, "Dismiss at \(dismiss.frame).")
            XCTAssertTrue(forward.isHittable)
            XCTAssertEqual(previousDateFrame, pending.frame)
            XCTAssertEqual(previousActionFrame, forward.frame)
            XCTAssertLessThanOrEqual(request.frame.maxY, forward.frame.minY)
            XCTAssertGreaterThanOrEqual(dismiss.frame.height, 44)
            dismiss.tap()
            XCTAssertFalse(explanation.exists)
            XCTAssertFalse(pending.isSelected)
            XCTAssertEqual(app.staticTexts["swap-selected-count"].label, "1 cover night selected")
            pending.tap()
            if explanation.frame.maxY > request.frame.minY {
                let top = app.buttons["swap-selection-back"].frame.maxY + 12
                let bottom = request.frame.minY - 12
                let x = explanation.frame.midX
                let screen = app.coordinate(withNormalizedOffset: .zero)
                let start = screen.withOffset(.init(dx: x, dy: bottom))
                let end = screen.withOffset(.init(dx: x, dy: top))
                start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.2)
                XCTAssertLessThanOrEqual(explanation.frame.maxY, request.frame.minY + 1, "The end of the reason should scroll into view.")
                XCTAssertEqual(pending.frame, previousDateFrame, "Scrolling the banner must leave the calendar stationary.")
            }
            dismiss.tap()
            for label in ["Available", "Selected", "Pending request"] {
                let key = app.staticTexts[label]
                revealPickerControl(key, in: app)
                XCTAssertGreaterThan(key.frame.width, 0)
            }
            try app.performAccessibilityAudit(for: .sufficientElementDescription)
            capture("State legend on compact phone at maximum text - " + theme, app: app)
            app.terminate()
        }
    }

    @MainActor
    func testUnavailableFeedbackStaysReachableWhileSwitchControlIsActive() throws {
        continueAfterFailure = false
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        let access = try XCTUnwrap(URL(string: "prefs:root=ACCESSIBILITY"))
        settings.open(access)
        let row = settings.cells.matching(NSPredicate(format: "label BEGINSWITH[c] 'Switch Control'")).firstMatch
        for _ in 0..<3 where !row.isHittable { settings.swipeUp() }
        guard row.isHittable else {
            settings.terminate()
            throw XCTSkip("The device’s Accessibility settings omit Switch Control.")
        }
        row.tap()
        let toggle = settings.switches["Switch Control"]
        guard toggle.waitForExistence(timeout: 5), toggle.isEnabled else {
            settings.terminate()
            throw XCTSkip("The device’s Settings does not offer an active Switch Control switch.")
        }
        func toggleSwitch() {
            toggle.coordinate(withNormalizedOffset: .init(dx: 0.9, dy: 0.5)).tap()
        }
        let initiallyEnabled = toggle.value as? String == "1"
        defer {
            settings.activate()
            if !initiallyEnabled && toggle.value as? String == "1" { toggleSwitch() }
            settings.terminate()
        }
        if !initiallyEnabled {
            toggleSwitch()
            let acknowledgement = settings.alerts.buttons["OK"]
            if acknowledgement.exists { acknowledgement.tap() }
        }
        guard toggle.value as? String == "1" else {
            throw XCTSkip("Switch Control requires a configured switch on this device.")
        }

        let app = openReferencePicker(row: "swap-taking", largestText: false, theme: "Dark")
        let pending = app.buttons["swap-night-2026-11-24"]
        tapPickerControl(pending, in: app)
        let reason = app.staticTexts["swap-month-inspection-reason"]
        XCTAssertEqual(reason.label, "A swap is pending for this night.")
        XCTAssertFalse(reason.waitForNonExistence(timeout: 3.5))
        let request = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'swap-inspected-request-'")).firstMatch
        XCTAssertTrue(request.isHittable)
        app.buttons["swap-unavailable-dismiss"].tap()
        XCTAssertFalse(reason.exists)
        XCTAssertEqual(app.staticTexts["swap-selected-count"].label, "0 return nights selected")
    }

    @MainActor
    func testHoldingUnavailableFeedbackPausesExpiryWithReduceMotion() throws {
        continueAfterFailure = false
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        let motion = try XCTUnwrap(URL(string: "prefs:root=ACCESSIBILITY&path=MOTION_TITLE"))
        settings.open(motion)
        let reduceMotion = settings.switches["Reduce Motion"]
        if !reduceMotion.exists {
            let row = settings.cells["MOTION_TITLE"]
            reveal(row, in: settings)
            row.tap()
        }
        XCTAssertTrue(reduceMotion.waitForExistence(timeout: 5))
        let initiallyEnabled = reduceMotion.value as? String == "1"
        func setMotionReduced(_ enabled: Bool) {
            let desired = enabled ? "1" : "0"
            let changed = NSPredicate(format: "value == %@", desired)
            for point in [0.90, 0.96, 0.88] where reduceMotion.value as? String != desired {
                reduceMotion.coordinate(withNormalizedOffset: .init(dx: point, dy: 0.5)).tap()
                let expectation = XCTNSPredicateExpectation(predicate: changed, object: reduceMotion)
                if XCTWaiter.wait(for: [expectation], timeout: 2) == .completed { break }
            }
            XCTAssertEqual(reduceMotion.value as? String, desired)
        }
        defer {
            settings.activate()
            XCTAssertTrue(settings.wait(for: .runningForeground, timeout: 4))
            setMotionReduced(initiallyEnabled)
            settings.terminate()
        }
        setMotionReduced(true)

        let app = openReferencePicker(row: "swap-taking", largestText: false, theme: "Light")
        tapPickerControl(app.buttons["swap-night-2026-11-25"], in: app)
        let blocked = app.buttons["swap-night-2026-11-27"]
        revealPickerControl(blocked, in: app)
        let frame = blocked.frame
        let action = app.buttons["swap-picker-done"]
        let actionFrame = action.frame
        blocked.tap()
        let reason = app.staticTexts["swap-month-inspection-reason"]
        XCTAssertEqual(reason.label, "All 4 children are with Patrick.")
        reason.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).press(forDuration: 3.5)
        XCTAssertTrue(reason.exists, "A continuous touch must pause the countdown.")
        XCTAssertTrue(reason.waitForNonExistence(timeout: 3.5))
        XCTAssertEqual(app.staticTexts["swap-selected-count"].label, "1 return night selected")
        XCTAssertEqual(blocked.frame, frame)
        XCTAssertEqual(action.frame, actionFrame)
        XCTAssertTrue(action.isHittable && action.isEnabled)
    }

    @MainActor
    func testMonthPickerKeepsReservationAndCaregiverCuesDistinctWithoutColor() throws {
        continueAfterFailure = false
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        let display = try XCTUnwrap(URL(string: "prefs:root=ACCESSIBILITY&path=DISPLAY_AND_TEXT"))
        func toggleControl() -> XCUIElement {
            settings.open(display)
            let control = settings.switches.matching(NSPredicate(format: "label CONTAINS[c] 'differentiate without color'")).firstMatch
            XCTAssertTrue(control.waitForExistence(timeout: 5))
            return control
        }
        let toggle = toggleControl()
        let initiallyEnabled = toggle.value as? String == "1"
        func tapSwitch(_ control: XCUIElement) {
            control.coordinate(withNormalizedOffset: .init(dx: 0.9, dy: 0.5)).tap()
        }
        defer {
            if !initiallyEnabled {
                let control = toggleControl()
                if control.value as? String == "1" { tapSwitch(control) }
            }
            settings.terminate()
        }
        if !initiallyEnabled { tapSwitch(toggle) }
        XCTAssertEqual(toggle.value as? String, "1")

        let app = openReferencePicker(row: "swap-giving", largestText: false, theme: "Light")
        let available = app.buttons["swap-night-2026-11-23"]
        tapPickerControl(available, in: app)
        XCTAssertTrue(available.isSelected)
        let reserved = app.buttons["swap-night-2026-11-24"]
        XCTAssertTrue((reserved.value as? String)?.contains("pending") == true)
        XCTAssertFalse(reserved.isSelected)
        XCTAssertEqual(app.buttons["swap-night-2026-11-27"].value as? String, "Available")
        XCTAssertTrue(app.buttons["swap-night-2026-11-25"].label.contains("Overnight with Alexis"))
        capture("Calendar states with Differentiate Without Color", app: app)
    }

    @MainActor
    private func openSchoolBreakForSplitSiblings() -> XCUIApplication {
        let app = launchAtLargestSize(november: true, siblingStay: "december-split", largestText: false)
        app.buttons["Next month"].tap()
        app.buttons["calendar-day-2026-12-09"].tap()
        let schoolBreak = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'School break,'")).firstMatch
        revealDayAction(schoolBreak, in: app)
        schoolBreak.tap()
        return app
    }

    @MainActor
    func testDateRangeCalendarReevaluatesCustodyForChildrenInTheEventDraft() {
        let app = openSchoolBreakForSplitSiblings()
        let dates = app.buttons["event-dates"]
        dates.tap()
        let split = app.buttons["event-range-day-2026-12-02"]
        XCTAssertTrue(split.label.contains("Everett, Patrick") && split.label.contains("Julio, Alexis"), split.label)
        app.buttons["Cancel"].tap()
        app.buttons["event-children"].tap()
        app.buttons["Julio"].tap()
        app.buttons["Done"].tap()
        dates.tap()
        XCTAssertTrue(split.label.contains("Patrick"), split.label)
        XCTAssertFalse(split.label.contains("Alexis") || split.label.contains("Split night"), split.label)
        XCTAssertEqual(app.staticTexts["event-range-count"].label, "3 days")
    }

    #if compiler(>=6.4)
    @MainActor
    func testVoiceOverTimedEventDatesAndTimeWheel() throws {
        guard #available(iOS 27, *) else { throw XCTSkip("VoiceOver automation requires iOS 27.") }
        continueAfterFailure = false
        let app = launchAtLargestSize(november: true, eventSiblings: true, largestText: false)
        app.buttons["calendar-day-2026-11-23"].tap()
        app.buttons["calendar-day-add-event"].tap()
        let title = app.textFields["Event title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.typeText("Family dinner\n")

        let service = XCUIDevice.shared.voiceOverService
        let initiallyEnabled = service.isEnabled
        addTeardownBlock { @MainActor in
            if !initiallyEnabled && service.isEnabled { try service.disable() }
        }
        if !initiallyEnabled { try service.enable() }
        func speech(_ element: XCUIElement) throws -> String {
            element.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap()
            return try service.currentSpeech().utterance.lowercased()
        }
        let startDate = app.buttons["event-date-Starts"]
        let startTime = app.buttons["event-time-Starts"]
        let endDate = app.buttons["event-date-Ends"]
        let endTime = app.buttons["event-time-Ends"]
        for field in [startDate, startTime, endDate, endTime] {
            let heard = field == startDate ? try speech(field) : try service.moveForward().utterance.lowercased()
            XCTAssertTrue(heard.contains(field.label.lowercased()), heard)
            if field == startDate || field == endDate {
                XCTAssertTrue(heard.contains("23") && heard.contains("2026"), heard)
            } else {
                XCTAssertTrue(heard.contains(field == startTime ? "3" : "4") ||
                              heard.contains(field == startTime ? "15" : "16"), heard)
            }
        }
        endTime.doubleTap()
        let context = app.staticTexts["event-time-context"]
        XCTAssertTrue(context.waitForExistence(timeout: 5))
        let contextSpeech = try speech(context)
        XCTAssertTrue(contextSpeech.contains("monday") && contextSpeech.contains("november") && contextSpeech.contains("23"), contextSpeech)
        let hour = app.pickerWheels.firstMatch
        XCTAssertTrue(hour.exists)
        let hourSpeech = try speech(hour)
        XCTAssertTrue(hourSpeech.contains("4") || hourSpeech.contains("16") || hourSpeech.contains("four"), hourSpeech)
        let cancel = app.buttons["event-picker-cancel"]
        XCTAssertTrue(try speech(cancel).contains("cancel"))
        cancel.doubleTap()
        XCTAssertTrue(endDate.waitForExistence(timeout: 5))
        XCTAssertTrue(try speech(endDate).contains("end date"))
        endDate.doubleTap()
        let active = app.buttons["event-range-end"]
        XCTAssertTrue(active.waitForExistence(timeout: 5))
        let heardEndpoint = try speech(active)
        XCTAssertTrue(heardEndpoint.contains("selected") && heardEndpoint.contains("ends"), heardEndpoint)
        let included = app.buttons["event-range-day-2026-11-23"]
        let heardDate = try speech(included)
        XCTAssertTrue(heardDate.contains("november 23") && heardDate.contains("in event range"), heardDate)
        XCTAssertEqual(app.staticTexts["event-range-count"].label, "1 calendar date")
    }

    @MainActor
    func testVoiceOverEventEndpointsAndRangeAcrossSplitAndUnscheduledDays() throws {
        guard #available(iOS 27, *) else { throw XCTSkip("VoiceOver automation requires iOS 27.") }
        continueAfterFailure = false
        let app = openSchoolBreakForSplitSiblings()
        app.buttons["event-dates"].tap()
        let grid = app.descendants(matching: .any)["event-range-calendar"].firstMatch
        XCTAssertTrue(grid.waitForExistence(timeout: 5))
        let start = app.buttons["event-range-start"]
        let end = app.buttons["event-range-end"]
        XCTAssertFalse(start.isSelected)
        XCTAssertTrue(end.isSelected)

        let service = XCUIDevice.shared.voiceOverService
        let wasEnabled = service.isEnabled
        addTeardownBlock { @MainActor in
            if !wasEnabled && service.isEnabled { try service.disable() }
        }
        if !wasEnabled { try service.enable() }
        func focus(_ element: XCUIElement) throws -> String {
            element.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap()
            return try service.currentSpeech().utterance.lowercased()
        }
        func awaitSelection(_ control: XCUIElement) {
            let active = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isSelected == true"), object: control)
            XCTAssertEqual(XCTWaiter.wait(for: [active], timeout: 3), .completed, control.debugDescription)
        }
        let endSpeech = try focus(end)
        XCTAssertTrue(endSpeech.contains("ends") && endSpeech.contains("selected"), endSpeech)
        XCTAssertTrue(try focus(start).contains("starts"))
        start.doubleTap()
        awaitSelection(start)
        let initialDate = grid.buttons["event-range-day-2026-12-02"]
        let splitSpeech = try focus(initialDate)
        for phrase in ["december 2", "split night", "everett", "patrick", "julio", "alexis", "outside event range"] {
            XCTAssertTrue(splitSpeech.contains(phrase), splitSpeech)
        }
        initialDate.doubleTap()
        awaitSelection(end)
        let fourth = grid.buttons["event-range-day-2026-12-04"]
        XCTAssertTrue(try focus(fourth).contains("in event range"))
        fourth.doubleTap()
        XCTAssertEqual(app.staticTexts["event-range-count"].label, "3 days")
        XCTAssertTrue(grid.buttons["event-range-day-2026-12-03"].isSelected)
        let previous = grid.buttons["Previous month"]
        XCTAssertTrue(try focus(previous).contains("previous month"))
        previous.doubleTap()
        let neutral = grid.buttons["event-range-day-2026-11-03"]
        let neutralSpeech = try focus(neutral)
        for phrase in ["november 3", "unscheduled", "outside event range"] {
            XCTAssertTrue(neutralSpeech.contains(phrase), neutralSpeech)
        }
        XCTAssertEqual(app.staticTexts["event-range-count"].label, "3 days")
    }

    @MainActor
    func testVoiceOverAnnouncesMonthCaregiversPendingAndSelectedNights() throws {
        try checkSpokenNights(row: "swap-giving", selectedKey: "2026-11-23",
                             expected: [("november 23", "patrick", "selected"),
                                        ("november 24", "patrick", "pending"),
                                        ("november 25", "alexis", "unavailable"),
                                        ("november 27", "patrick", "available")])
    }

    @MainActor
    func testVoiceOverAnnouncesReturnNightsFromTheCoParentsSchedule() throws {
        try checkSpokenNights(row: "swap-taking", selectedKey: "2026-11-25",
                             expected: [("november 23", "patrick", "unavailable"),
                                        ("november 24", "patrick", "pending"),
                                        ("november 25", "alexis", "selected"),
                                        ("november 26", "alexis", "available")])
    }

    @MainActor
    func testVoiceOverPagesTheMonthPickerAndActivatesABlockedNight() throws {
        guard #available(iOS 27, *) else { throw XCTSkip("VoiceOver automation requires iOS 27.") }
        continueAfterFailure = false
        let app = openReferencePicker(row: "swap-giving", largestText: false, theme: "Dark")
        let grid = app.scrollViews["swap-month-content"]
        let next = grid.buttons["Next month"]
        let previous = grid.buttons["Previous month"]
        revealPickerControl(next, in: app)
        let service = XCUIDevice.shared.voiceOverService
        let wasEnabled = service.isEnabled
        defer { if !wasEnabled { try? service.disable() } }
        if !wasEnabled { try service.enable() }
        func focus(_ element: XCUIElement) throws -> String {
            element.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap()
            return try service.currentSpeech().utterance.lowercased()
        }
        XCTAssertTrue(try focus(next).contains("next month"))
        next.doubleTap()
        XCTAssertEqual(grid.staticTexts["swap-month-title"].label, "December 2026")
        let heading = try focus(grid.staticTexts["swap-month-title"])
        XCTAssertTrue(heading.contains("december") && heading.contains("2026"), heading)
        XCTAssertTrue(try focus(previous).contains("previous month"))
        previous.doubleTap()
        XCTAssertEqual(grid.staticTexts["swap-month-title"].label, "November 2026")
        let blocked = grid.buttons["swap-night-2026-11-24"]
        let nightSpeech = try focus(blocked)
        XCTAssertTrue(nightSpeech.contains("november 24") && nightSpeech.contains("pending"), nightSpeech)
        blocked.doubleTap()
        let reason = app.staticTexts["swap-month-inspection-reason"]
        XCTAssertTrue(reason.waitForExistence(timeout: 5))
        XCTAssertFalse(reason.waitForNonExistence(timeout: 3.5), "The VoiceOver action must outlive the standard countdown.")
        XCTAssertTrue(try focus(reason).contains("a swap is pending"))
        XCTAssertEqual(app.staticTexts["swap-selected-count"].label, "0 cover nights selected")
        XCTAssertFalse(app.buttons["swap-picker-done"].isEnabled)
        let dismiss = app.buttons["swap-unavailable-dismiss"]
        XCTAssertTrue(try focus(dismiss).contains("dismiss"))
        dismiss.doubleTap()
        XCTAssertFalse(reason.exists)
        _ = try focus(blocked)
        blocked.doubleTap()
        let request = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'swap-inspected-request-'")).firstMatch
        XCTAssertTrue(try focus(request).contains("view request"))
        request.doubleTap()
        XCTAssertEqual(app.staticTexts["schedule-request-status"].label, "Waiting for Alexis")
        let back = app.buttons["schedule-request-back"]
        _ = try focus(back)
        back.doubleTap()
        XCTAssertEqual(grid.staticTexts["swap-month-title"].label, "November 2026")
        XCTAssertFalse(reason.exists)
        XCTAssertEqual(app.staticTexts["swap-selected-count"].label, "0 cover nights selected")
        let unavailable = grid.buttons["swap-night-2026-11-25"]
        let unavailableSpeech = try focus(unavailable)
        XCTAssertTrue(unavailableSpeech.contains("all 4 children are with alexis") ||
                      unavailableSpeech.contains("all four children are with alexis"), unavailableSpeech)
    }

    @MainActor
    func testVoiceOverAnnouncesFullDateAndStateInTheNightEditor() throws {
        guard #available(iOS 27, *) else { throw XCTSkip("VoiceOver automation requires iOS 27.") }
        let app = launchAtLargestSize(november: true, siblingStay: "swap-week", largestText: false)
        app.buttons["calendar-child-picker"].tap()
        app.buttons["Everett"].tap()
        app.buttons["calendar-day-2026-11-23"].tap()
        let adjustment = app.dayAdjustment()
        revealDayAction(adjustment, in: app)
        adjustment.tap()
        app.buttons["swap-taking"].tap()
        for key in ["2026-11-25", "2026-11-26", "2026-11-30"] {
            tapPickerControl(app.buttons["swap-night-" + key], in: app)
        }
        tapPickerControl(app.scrollViews["swap-month-content"].buttons["Next month"], in: app)
        for key in ["2026-12-01", "2026-12-04"] {
            tapPickerControl(app.buttons["swap-night-" + key], in: app)
        }
        tapPickerControl(app.buttons["swap-selected-more"], in: app)
        app.buttons["swap-selected-night-2026-11-26"].tap()
        XCTAssertEqual(app.staticTexts["swap-selected-count-summary"].label, "4 nights selected")

        let service = XCUIDevice.shared.voiceOverService
        let alreadyEnabled = service.isEnabled
        defer {
            if !alreadyEnabled {
                do { try service.disable() } catch { XCTFail("Could not restore VoiceOver: " + error.localizedDescription) }
            }
        }
        if !alreadyEnabled { try service.enable() }
        var speech = [(try? service.currentSpeech().utterance.lowercased()) ?? ""]
        for _ in 0..<18 {
            if speech.contains(where: { $0.contains("november 25") }) &&
                speech.contains(where: { $0.contains("november 26") }) { break }
            speech.append(try service.moveForward().utterance.lowercased())
        }
        let transcript = speech.joined(separator: "\n")
        XCTAssertTrue(speech.contains {
            $0.contains("wednesday") && $0.contains("november 25") && $0.contains("2026") &&
                $0.contains("selected") && !$0.contains("not selected")
        }, transcript)
        XCTAssertTrue(speech.contains {
            $0.contains("thursday") && $0.contains("november 26") && $0.contains("2026") &&
                $0.contains("not selected")
        }, transcript)
    }

    @MainActor
    private func checkSpokenNights(row: String, selectedKey: String,
                                   expected: [(date: String, caregiver: String, state: String)]) throws {
        guard #available(iOS 27, *) else { throw XCTSkip("VoiceOver automation requires iOS 27.") }
        let app = openReferencePicker(row: row, largestText: false, theme: "Dark")
        tapPickerControl(app.buttons["swap-night-" + selectedKey], in: app)
        XCTAssertFalse(app.buttons["swap-night-2026-11-24"].isSelected)
        XCTAssertTrue(app.buttons["swap-night-2026-11-24"].isEnabled)
        let service = XCUIDevice.shared.voiceOverService
        let alreadyEnabled = service.isEnabled
        defer {
            if !alreadyEnabled {
                do { try service.disable() } catch { XCTFail("Could not restore VoiceOver: " + error.localizedDescription) }
            }
        }
        if !alreadyEnabled { try service.enable() }
        var speech = [(try? service.currentSpeech().utterance.lowercased()) ?? ""]
        for _ in 0..<75 {
            if expected.allSatisfy({ sample in speech.contains { $0.contains(sample.date) } }) { break }
            speech.append(try service.moveForward().utterance.lowercased())
        }
        let transcript = speech.joined(separator: "\n")
        for sample in expected {
            XCTAssertTrue(speech.contains { utterance in
                utterance.contains(sample.date) && utterance.contains("2026") && utterance.contains("with " + sample.caregiver) &&
                    utterance.components(separatedBy: CharacterSet.letters.inverted).contains(sample.state)
            }, transcript)
        }
    }

    @MainActor
    func testVoiceOverReadsTheFirstCalendarDate() throws {
        guard #available(iOS 27, *) else { throw XCTSkip("VoiceOver automation requires iOS 27.") }
        let app = XCUIApplication()
        app.launchEnvironment["TW_TEST_RUN"] = UUID().uuidString
        app.launchEnvironment["TW_TEST_SKIP_SETUP"] = "1"
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.large.rawValue]
        app.launch()
        let service = XCUIDevice.shared.voiceOverService
        let wasEnabled = service.isEnabled
        defer {
            if !wasEnabled { do { try service.disable() } catch { XCTFail("Could not restore VoiceOver: " + error.localizedDescription) } }
        }
        if !wasEnabled { try service.enable() }
        var spoken: String
        do { spoken = try service.currentSpeech().utterance }
        catch let error as NSError where error.domain == XCUIVoiceOverServiceErrorDomain &&
            error.code == XCUIVoiceOverService.Error.noSpeech.rawValue { spoken = "" }
        for _ in 0..<25 where !spoken.localizedCaseInsensitiveContains("Unscheduled") {
            spoken = try service.moveForward().utterance
        }
        let year = Calendar.current.component(.year, from: .now)
        XCTAssertTrue(spoken.localizedCaseInsensitiveContains("Unscheduled"), spoken)
        XCTAssertTrue(spoken.contains(String(year)), spoken)
    }
    #endif

    func testReturnNightFooterKeepsBothCountsAndEditedMonthAtMaximumText() throws {
        let app = launchAtLargestSize(november: true, siblingStay: "swap-week")
        app.buttons["calendar-child-picker"].tap()
        app.buttons["Everett"].tap()
        let date = app.buttons["calendar-day-2026-11-23"]
        reveal(date, in: app)
        date.tap()
        let adjustment = app.dayAdjustment()
        revealDayAction(adjustment, in: app)
        adjustment.tap()
        app.buttons["swap-giving"].tap()
        for key in ["2026-11-23", "2026-11-24", "2026-11-27"] {
            tapPickerControl(app.buttons["swap-night-" + key], in: app)
        }
        let forward = app.buttons["swap-picker-done"]
        forward.tap()
        XCTAssertEqual(app.buttons["swap-selection-back"].label, "Back to Cover nights")
        XCTAssertEqual(app.staticTexts["swap-selected-count"].label, "0 return nights selected")
        XCTAssertFalse(forward.isEnabled)

        let coverCount = app.staticTexts["swap-cover-count"]
        XCTAssertEqual(coverCount.label, "Mom would cover 3 nights.")
        tapPickerControl(app.buttons["swap-night-2026-11-30"], in: app)
        tapPickerControl(app.scrollViews["swap-month-content"].buttons["Next month"], in: app)
        tapPickerControl(app.buttons["swap-night-2026-12-01"], in: app)
        let friday = app.buttons["swap-night-2026-12-18"]
        tapPickerControl(friday, in: app)
        let month = app.staticTexts["swap-month-title"]
        let monthList = app.scrollViews["swap-month-content"]
        XCTAssertEqual(month.label, "December 2026")
        XCTAssertTrue(friday.isSelected)
        let ineligible = app.buttons["swap-night-2026-12-16"]
        XCTAssertTrue(ineligible.isEnabled)
        XCTAssertTrue((ineligible.value as? String)?.contains("Unavailable") == true)
        tapPickerControl(ineligible, in: app)
        XCTAssertTrue(app.staticTexts["swap-month-inspection-reason"].exists)
        capture("Return month and inspected night at maximum text size", app: app)

        let count = app.staticTexts["swap-selected-count"]
        let more = app.buttons["swap-selected-more"]
        XCTAssertEqual(count.label, "3 return nights selected")
        XCTAssertTrue(forward.isHittable && forward.isEnabled)
        XCTAssertEqual(forward.label, "Review swap")
        XCTAssertGreaterThanOrEqual(more.frame.height, 44)
        XCTAssertGreaterThanOrEqual(forward.frame.height, 44)
        let novemberChip = app.buttons["swap-chip-2026-11-30"]
        let keys = ["2026-11-30", "2026-12-01", "2026-12-18"]
        let visible = keys.filter { app.buttons["swap-chip-" + $0].exists }
        XCTAssertEqual(visible, Array(keys.prefix(visible.count)))
        XCTAssertEqual(more.label, "+\(keys.count - visible.count) more")
        revealSummary(coverCount, in: monthList)
        monthList.swipeUp()
        XCTAssertEqual(count.label, "3 return nights selected")
        XCTAssertFalse(app.staticTexts["swap-month-breakdown"].exists)
        XCTAssertTrue(coverCount.isHittable && forward.isHittable)
        capture("Three return nights with cover count at maximum text size", app: app)
        XCTAssertEqual(coverCount.frame.minY - more.frame.maxY, 8, accuracy: 2)
        XCTAssertGreaterThanOrEqual(forward.frame.minY - coverCount.frame.maxY, 23)
        let buttonText = try visibleText(in: forward)
        XCTAssertTrue(buttonText.contains("review") && buttonText.contains("swap"), buttonText)
        let helperText = try visibleText(in: coverCount)
        XCTAssertTrue(helperText.contains("mom") && helperText.contains("3 nights"), helperText)
        more.tap()
        XCTAssertEqual(app.staticTexts["swap-selected-title"].label, "Dad’s return nights")
        let november = app.buttons["swap-selected-night-2026-11-30"]
        november.tap()
        XCTAssertTrue(november.exists && !november.isSelected)
        app.buttons["swap-selected-cancel"].tap()
        XCTAssertTrue(friday.isSelected)
        XCTAssertEqual(month.label, "December 2026")
        XCTAssertEqual(count.label, "3 return nights selected")
        more.tap()
        XCTAssertTrue(november.isSelected)
        november.tap()
        app.buttons["swap-selected-done"].tap()
        XCTAssertTrue(friday.isSelected)
        XCTAssertEqual(month.label, "December 2026")
        XCTAssertEqual(count.label, "2 return nights selected")
        XCTAssertEqual(coverCount.label, "Mom would cover 3 nights.")
        XCTAssertFalse(novemberChip.exists)
        XCTAssertTrue(forward.isHittable && forward.isEnabled)
    }

    @MainActor
    func testReviewSwapKeepsCaregiverChangesAndSendReachableAtMaximumText() throws {
        continueAfterFailure = false
        let app = launchAtLargestSize(november: true, siblingStay: "swap-tiles")
        let day = app.buttons["calendar-day-2026-11-25"]
        reveal(day, in: app)
        day.tap()
        let adjust = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-adjust-'")).firstMatch
        revealDayAction(adjust, in: app)
        adjust.tap()
        app.buttons["swap-giving"].tap()

        let monthContent = app.scrollViews["swap-month-content"]
        let forward = app.buttons["swap-picker-done"]
        var count = 0
        func select(_ dates: [String]) {
            for date in dates {
                let night = app.buttons["swap-night-" + date]
                tapPickerControl(night, in: app)
                XCTAssertTrue(night.isSelected, date)
                count += 1
                XCTAssertTrue(app.staticTexts["swap-selected-count"].label.hasPrefix("\(count) "), date)
            }
        }
        func advanceMonth() {
            let next = monthContent.buttons["Next month"]
            let header = app.buttons["swap-selection-close"]
            revealAbovePinnedAction(next, in: monthContent, above: forward, header: header, app: app)
            let range = app.staticTexts["swap-month-title"]
            let original = range.label
            next.tap()
            XCTAssertNotEqual(range.label, original)
            XCTAssertTrue(app.staticTexts["swap-selected-count"].label.hasPrefix("\(count) "))
        }
        select(["2026-11-25", "2026-11-26"])
        advanceMonth()
        select(["2026-12-04", "2026-12-05", "2026-12-06"])
        forward.tap()
        count = 0
        select(["2026-11-27", "2026-11-28", "2026-11-29"])
        advanceMonth()
        select(["2026-12-02", "2026-12-03"])
        let pickerMonth = app.staticTexts["swap-month-title"].label
        forward.tap()

        let review = app.scrollViews["swap-review-scroll"]
        let headline = app.staticTexts["swap-review-headline"]
        XCTAssertTrue(headline.waitForExistence(timeout: 5))
        XCTAssertEqual(headline.label, "5 nights for 5 nights")
        XCTAssertEqual(app.staticTexts["swap-review-condition"].label, "If accepted")
        XCTAssertEqual(app.staticTexts["swap-review-transfer-return"].label, "Patrick gets 5 nights")
        XCTAssertEqual(app.staticTexts["swap-review-transfer-cover"].label, "Alexis gets 5 nights")
        let scope = app.staticTexts["swap-review-children"]
        for child in ["Everett", "Elijah", "Jordon", "Julio"] {
            XCTAssertTrue(scope.label.contains(child), scope.label)
        }
        let send = app.buttons["swap-review-send"]
        XCTAssertTrue(send.isEnabled && send.isHittable)
        XCTAssertEqual(send.label, "Send request to Alexis")
        XCTAssertGreaterThanOrEqual(send.frame.height, 44)
        let sendY = send.frame.minY
        let header = app.navigationBars["Review swap"]
        func scrollTo(_ element: XCUIElement) {
            revealAbovePinnedAction(element, in: review, above: send, header: header, app: app)
        }
        capture("Exchange headline and send button on iPhone SE at maximum text", app: app)

        let firstNight = app.descendants(matching: .any)["swap-review-2026-11-25"].firstMatch
        XCTAssertFalse(firstNight.exists)
        let disclosure = app.buttons["swap-review-disclosure"]
        scrollTo(disclosure)
        XCTAssertEqual(disclosure.label, "See night-by-night changes")
        XCTAssertGreaterThanOrEqual(disclosure.frame.height, 44)
        disclosure.tap()
        XCTAssertEqual(disclosure.label, "Hide all 10 nights")
        XCTAssertTrue(firstNight.exists)
        let lastNight = app.descendants(matching: .any)["swap-review-2026-12-06"].firstMatch
        scrollTo(lastNight)
        XCTAssertEqual(send.frame.minY, sendY, accuracy: 2)
        XCTAssertTrue(send.isHittable)
        XCTAssertTrue(lastNight.label.contains("Patrick") && lastNight.label.contains("Alexis"), lastNight.label)
        try app.performAccessibilityAudit(for: .sufficientElementDescription)
        capture("Final swap night with send reachable on iPhone SE at maximum text", app: app)

        #if compiler(>=6.4)
        if #available(iOS 27, *) {
            scrollTo(firstNight)
            try verifyReviewSpeech()
        }
        #endif
        let back = app.buttons["swap-selection-back"]
        XCTAssertEqual(back.label, "Back to Return nights")
        back.tap()
        XCTAssertEqual(app.staticTexts["swap-month-title"].label, pickerMonth)
        XCTAssertEqual(app.staticTexts["swap-selected-count"].label, "5 return nights selected")
        XCTAssertEqual(app.staticTexts["swap-cover-count"].label, "Alexis would cover 5 nights.")
        XCTAssertTrue(app.buttons["swap-night-2026-12-03"].isSelected)
    }

    @MainActor
    func testIncomingSwapKeepsBothDecisionsReachableAtMaximumText() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment = ["TW_TEST_RUN": UUID().uuidString, "TW_TEST_SKIP_SETUP": "1",
                                 "TW_TEST_JOINED_FAMILY": "1", "TW_TEST_CALENDAR_NOVEMBER": "1",
                                 "TW_TEST_SIBLING_STAY": "pending-swaps", "TW_TEST_SWAP_RECIPIENT": "1",
                                 "TW_TEST_PENDING_SWAP": "1"]
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue]
        app.launch()
        app.openHomeTab()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'home-request-'")).firstMatch
        reveal(row, in: app)
        XCTAssertTrue(row.label.contains("Patrick asks for") && row.label.contains("Waiting for Alexis"), row.label)
        row.tap()
        let title = app.navigationBars["Swap request"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["schedule-request-status"].label, "Patrick requested a swap")
        XCTAssertEqual(app.staticTexts["swap-review-count-return"].label, "2 nights")
        XCTAssertEqual(app.staticTexts["swap-review-count-cover"].label, "2 nights")
        let accept = app.buttons["schedule-request-approve"]
        let decline = app.buttons["schedule-request-decline"]
        XCTAssertEqual(accept.label, "Accept request")
        XCTAssertEqual(decline.label, "Decline request")
        let scroll = app.scrollViews["swap-review-scroll"]
        let details = app.buttons["swap-review-details"]
        reveal(details, in: scroll)
        details.tap()
        for date in ["2026-11-25", "2026-11-26", "2026-11-27", "2026-11-28"] {
            let text = app.descendants(matching: .any)["swap-review-night-" + date].firstMatch.label
            XCTAssertTrue(text.contains("Patrick") && text.contains("Alexis"))
        }
        for button in [accept, decline] {
            if !button.isHittable { reveal(button, in: scroll) }
            XCTAssertTrue(button.isHittable)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44)
        }
        try app.performAccessibilityAudit(for: .sufficientElementDescription)
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(scroll.waitForExistence(timeout: 4))
        XCTAssertGreaterThan(scroll.frame.height, 100)
        reveal(decline, in: scroll)
        decline.tap()
        XCTAssertTrue(app.staticTexts["Declined"].waitForExistence(timeout: 5))
        XCTAssertFalse(accept.exists || decline.exists)
    }

    func testPendingSwapRetryPreservesAllFourNightsAtMaximumText() throws {
        continueAfterFailure = false
        let app = launchAtLargestSize(november: true, siblingStay: "pending-swaps", failFirstSwap: true)
        let day = app.buttons["calendar-day-2026-11-25"]
        reveal(day, in: app)
        day.tap()
        let adjust = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-adjust-'")).firstMatch
        revealDayAction(adjust, in: app)
        adjust.tap()
        app.buttons["swap-giving"].tap()

        let dates = ["2026-11-25", "2026-11-26", "2026-11-27", "2026-11-28"]
        for side in [dates.prefix(2), dates.suffix(2)] {
            for date in side {
                let night = app.buttons["swap-night-" + date]
                tapPickerControl(night, in: app)
                XCTAssertTrue(night.isSelected)
            }
            app.buttons["swap-picker-done"].tap()
        }
        let send = app.buttons["swap-review-send"]
        XCTAssertEqual(send.label, "Send request to Alexis")
        send.tap()
        XCTAssertEqual(send.label, "Retry sending request")
        XCTAssertTrue(send.isEnabled && send.isHittable)
        XCTAssertEqual(app.staticTexts["swap-validation"].label, "The request could not be sent. Try again.")
        XCTAssertEqual(app.staticTexts["swap-review-headline"].label, "2 nights for 2 nights")
        XCTAssertEqual(app.staticTexts["swap-review-children"].label, "For Everett, Elijah, Jordon, and Julio")
        XCTAssertEqual(app.buttons["swap-review-disclosure"].label, "See night-by-night changes")
        XCTAssertFalse(app.staticTexts["swap-sent-confirmation"].exists)
        let ranges = app.scrollViews["swap-review-scroll"].descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'swap-review-range-'"))
        func visibleRanges() -> [String: String] {
            Dictionary(uniqueKeysWithValues: ranges.allElementsBoundByIndex.map { ($0.identifier, $0.label) })
        }
        let draftRanges = visibleRanges()
        XCTAssertFalse(draftRanges.isEmpty)
        capture("November retry at maximum text - Draft", app: app)
        send.doubleTap()
        let confirmation = app.staticTexts["swap-sent-confirmation"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        XCTAssertEqual(confirmation.label, "Swap request sent to Alexis")
        XCTAssertFalse(app.navigationBars["Review swap"].exists)
        XCTAssertFalse(app.navigationBars["Swap request"].exists)
        XCTAssertTrue(day.isSelected)

        app.openHomeTab()
        let pending = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'home-request-'"))
        reveal(pending.firstMatch, in: app)
        XCTAssertEqual(pending.count, 1)
        let submittedID = pending.firstMatch.identifier
        pending.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Swap request"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["schedule-request-status"].label, "Waiting for Alexis")
        XCTAssertEqual(app.staticTexts["schedule-request-children"].label, "For Everett, Elijah, Jordon & Julio")
        let close = app.buttons["schedule-request-close"]
        XCTAssertTrue(close.isHittable)
        let withdraw = app.buttons["schedule-request-withdraw"]
        XCTAssertTrue(withdraw.isEnabled)
        XCTAssertGreaterThanOrEqual(withdraw.frame.height, 44)
        capture("Pending swap receipt after retry at maximum text", app: app)
        let content = app.scrollViews["swap-review-scroll"]
        let header = app.navigationBars["Swap request"]
        let disclosure = app.buttons["swap-review-details"]
        reveal(disclosure, in: content)
        XCTAssertEqual(disclosure.label, "Night-by-night changes")
        disclosure.tap()
        for (index, date) in dates.enumerated() {
            let row = app.descendants(matching: .any)["swap-review-night-" + date].firstMatch
            let current = index < 2 ? "Patrick" : "Alexis"
            let proposed = index < 2 ? "Alexis" : "Patrick"
            XCTAssertTrue(row.label.contains(proposed + " if accepted. Scheduled with " + current), row.label)
        }
        if !withdraw.isHittable { reveal(withdraw, in: content) }
        XCTAssertTrue(withdraw.isHittable && close.isHittable)
        capture("Pending swap decisions at maximum text", app: app)
        try app.performAccessibilityAudit(for: .sufficientElementDescription)
        close.tap()

        reveal(pending.firstMatch, in: app)
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending.firstMatch.identifier, submittedID)
        XCTAssertTrue(pending.firstMatch.label.contains("Waiting for Alexis"))

        app.terminate()
        app.launchEnvironment["TW_TEST_SWAP_RECIPIENT"] = "1"
        app.launch()
        app.openHomeTab()
        let incoming = app.buttons[submittedID]
        reveal(incoming, in: app)
        incoming.tap()
        XCTAssertTrue(header.waitForExistence(timeout: 5))
        XCTAssertEqual(disclosure.label, "Night-by-night changes")
        XCTAssertEqual(app.staticTexts["swap-review-transfer-return"].label, "Patrick gets")
        XCTAssertEqual(app.staticTexts["swap-review-condition"].label, "If accepted · November 2026")
        XCTAssertEqual(app.staticTexts["swap-review-transfer-cover"].label, "Alexis gets")
        for (index, date) in dates.enumerated() {
            let side = index < 2 ? "cover" : "return"
            let cell = app.descendants(matching: .any)["swap-review-date-" + side + "-" + date].firstMatch
            XCTAssertTrue(cell.exists)
        }
        let accept = app.buttons["schedule-request-approve"]
        let decline = app.buttons["schedule-request-decline"]
        for action in [accept, decline] {
            if !action.isHittable { reveal(action, in: content) }
            XCTAssertTrue(action.isHittable)
        }
        capture("November retry at maximum text - Recipient", app: app)
    }

    #if compiler(>=6.4)
    @available(iOS 27, *)
    @MainActor
    private func verifyReviewSpeech() throws {
        let voiceOver = XCUIDevice.shared.voiceOverService
        let wasEnabled = voiceOver.isEnabled
        defer {
            if !wasEnabled {
                do { try voiceOver.disable() } catch { XCTFail("Could not restore VoiceOver: " + error.localizedDescription) }
            }
        }
        if !wasEnabled { try voiceOver.enable() }
        var utterances = [(try? voiceOver.currentSpeech().utterance.lowercased()) ?? ""]
        func announces(_ date: String, from current: String, to proposed: String) -> Bool {
            utterances.contains { words in
                guard words.contains(date), let currentPlan = words.range(of: "current plan"),
                      let caregiver = words.range(of: current, range: currentPlan.upperBound..<words.endIndex),
                      let proposedColumn = words.range(of: "proposed", range: caregiver.upperBound..<words.endIndex)
                else { return false }
                return words[proposedColumn.upperBound...].contains(proposed)
            }
        }
        for _ in 0..<35 {
            if announces("november 25", from: "patrick", to: "alexis") &&
                announces("november 27", from: "alexis", to: "patrick") { break }
            utterances.append(try voiceOver.moveForward().utterance.lowercased())
        }
        XCTAssertTrue(announces("november 25", from: "patrick", to: "alexis"), utterances.joined(separator: "\n"))
        XCTAssertTrue(announces("november 27", from: "alexis", to: "patrick"), utterances.joined(separator: "\n"))
    }
    #endif

    private func revealSummary(_ button: XCUIElement, in list: XCUIElement) {
        // Scroll from the list inset so the whole summary clears the pinned action.
        let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.78))
        let end = list.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.23))
        for _ in 0..<6 where !button.exists || !button.isHittable || button.frame.maxY > list.frame.maxY {
            start.press(forDuration: 0, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
        }
        XCTAssertTrue(button.isHittable)
    }

    func testFiveNightsShowFewerChipsWhenTextGrows() {
        continueAfterFailure = false
        let november = ["2026-11-27", "2026-11-28", "2026-11-29"]
        let december = ["2026-12-02", "2026-12-03"]
        let keys = november + december
        var standardChipCount = 0
        for largest in [false, true] {
            let app = launchAtLargestSize(november: true, siblingStay: "swap-week", largestText: largest)
            app.buttons["calendar-child-picker"].tap()
            app.buttons["Everett"].tap()
            let date = app.buttons["calendar-day-2026-11-23"]
            reveal(date, in: app)
            date.tap()
            let adjustment = app.dayAdjustment()
            revealDayAction(adjustment, in: app)
            adjustment.tap()
            app.buttons["swap-giving"].tap()
            let breakdown = app.staticTexts["swap-month-breakdown"]
            for key in november { tapPickerControl(app.buttons["swap-night-" + key], in: app) }
            XCTAssertFalse(breakdown.exists)
            tapPickerControl(app.scrollViews["swap-month-content"].buttons["Next month"], in: app)
            for key in december { tapPickerControl(app.buttons["swap-night-" + key], in: app) }

            let chips = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'swap-chip-'"))
            let count = app.staticTexts["swap-selected-count"]
            let more = app.buttons["swap-selected-more"]
            XCTAssertEqual(count.label, "5 cover nights selected")
            let list = app.scrollViews.containing(.button, identifier: "swap-night-2026-12-02").firstMatch
            if largest {
                list.swipeUp()
                XCTAssertEqual(count.label, "5 cover nights selected", "A swipe on the month changed the draft.")
            }
            revealSummary(breakdown, in: list)
            list.swipeUp()
            XCTAssertEqual(count.label, "5 cover nights selected")
            XCTAssertEqual(breakdown.label, "2 this month · 3 in other months")
            XCTAssertEqual(more.frame.minY - count.frame.maxY, 8, accuracy: 2)
            XCTAssertEqual(breakdown.frame.minY - more.frame.maxY, 8, accuracy: 2)
            XCTAssertEqual(chips.allElementsBoundByIndex.map(\.identifier),
                           keys.prefix(chips.count).map { "swap-chip-" + $0 })
            XCTAssertEqual(more.label, "+\(5 - chips.count) more")
            if largest { XCTAssertLessThan(chips.count, standardChipCount) }
            else { standardChipCount = chips.count }
            print("Five nights at \(largest ? "maximum" : "standard") text: \(chips.count) chips, \(more.label)")

            let forward = app.buttons["swap-picker-done"]
            XCTAssertTrue(forward.isHittable)
            let footerY = forward.frame.minY
            XCTAssertGreaterThanOrEqual(footerY - breakdown.frame.maxY, 23)
            let monthHeaderY = app.buttons["swap-selection-back"].frame.minY
            let visibleMonth = app.staticTexts["swap-month-title"].label
            let dec2 = app.buttons["swap-night-2026-12-02"]
            capture("Five cover nights at " + (largest ? "maximum" : "standard") + " text", app: app)
            more.tap()
            let editorCount = app.staticTexts["swap-selected-count-summary"]
            XCTAssertEqual(editorCount.label, "5 nights selected")
            let editorDates = app.scrollViews["swap-selected-dates-scroll"]
            for key in december {
                let tile = app.buttons["swap-selected-night-" + key]
                if largest { revealSummary(tile, in: editorDates) }
                tile.tap()
                XCTAssertTrue(tile.exists && !tile.isSelected)
            }
            XCTAssertEqual(editorCount.label, "3 nights selected")
            app.buttons["swap-selected-done"].tap()
            XCTAssertEqual(count.label, "3 cover nights selected")
            XCTAssertEqual(breakdown.label, "0 this month · 3 in other months")
            XCTAssertFalse(dec2.isSelected)
            XCTAssertFalse(app.buttons["swap-night-2026-12-03"].isSelected)
            XCTAssertEqual(forward.frame.minY, footerY, accuracy: 2)
            XCTAssertEqual(app.buttons["swap-selection-back"].frame.minY, monthHeaderY, accuracy: 2)
            XCTAssertEqual(app.staticTexts["swap-month-title"].label, visibleMonth)
            if chips.count == november.count {
                XCTAssertFalse(more.exists)
            } else {
                XCTAssertEqual(more.label, "+\(november.count - chips.count) more")
            }
            capture("Three remaining November nights at " + (largest ? "maximum" : "standard") + " text", app: app)
            app.terminate()
        }
    }

    func testLongSwapSelectionRetainsDatesAndActionsAtMaximumText() throws {
        let app = launchAtLargestSize(november: true, siblingStay: "swap-week")
        app.buttons["calendar-child-picker"].tap()
        app.buttons["Everett"].tap()
        let date = app.buttons["calendar-day-2026-11-23"]
        reveal(date, in: app)
        date.tap()
        let adjustment = app.dayAdjustment()
        revealDayAction(adjustment, in: app)
        adjustment.tap()
        app.buttons["swap-giving"].tap()

        let months = [
            ["2026-11-23", "2026-11-24", "2026-11-27", "2026-11-28", "2026-11-29"],
            ["2026-12-02", "2026-12-03", "2026-12-07", "2026-12-08", "2026-12-11"]
        ]
        for (index, dates) in months.enumerated() {
            if index > 0 { tapPickerControl(app.scrollViews["swap-month-content"].buttons["Next month"], in: app) }
            for key in dates {
                let night = app.buttons["swap-night-" + key]
                XCTAssertTrue(night.isEnabled, key)
                tapPickerControl(night, in: app)
                XCTAssertTrue(night.isSelected, key)
                if key == "2026-11-23" {
                    let chip = app.buttons["swap-chip-" + key]
                    XCTAssertEqual(chip.label, "Remove Monday, November 23, 2026")
                    tapPickerControl(chip, in: app)
                    XCTAssertFalse(night.isSelected)
                    XCTAssertEqual(app.staticTexts["swap-selected-count"].label, "0 cover nights selected")
                    tapPickerControl(night, in: app)
                }
            }
        }

        let count = app.staticTexts["swap-selected-count"]
        let more = app.buttons["swap-selected-more"]
        let forward = app.buttons["swap-picker-done"]
        XCTAssertEqual(count.label, "10 cover nights selected")
        XCTAssertTrue(forward.isHittable && forward.isEnabled)
        let selectedDates = months.flatMap { $0 }
        let visibleDates = selectedDates.filter { app.buttons["swap-chip-" + $0].exists }
        XCTAssertEqual(visibleDates, Array(selectedDates.prefix(visibleDates.count)))
        XCTAssertEqual(more.label, "+\(selectedDates.count - visibleDates.count) more")
        let monthList = app.scrollViews.containing(.button, identifier: "swap-night-2026-12-11").firstMatch
        revealSummary(more, in: monthList)
        XCTAssertEqual(count.label, "10 cover nights selected")
        capture("Ten selected nights at maximum text size", app: app)

        more.tap()
        let title = app.staticTexts["swap-selected-title"]
        let cancel = app.buttons["swap-selected-cancel"]
        let done = app.buttons["swap-selected-done"]
        XCTAssertEqual(title.label, "Nights Mom would cover")
        XCTAssertTrue(cancel.isHittable && done.isHittable)
        XCTAssertGreaterThanOrEqual(cancel.frame.height, 44)
        XCTAssertGreaterThanOrEqual(done.frame.height, 44)
        let visibleTitle = try visibleText(in: title)
        XCTAssertTrue(visibleTitle.contains("mom") && visibleTitle.contains("cover"), visibleTitle)
        let checkedCount = app.staticTexts["swap-selected-count-summary"]
        XCTAssertEqual(checkedCount.label, "10 nights selected")
        let children = app.staticTexts["swap-selected-children"]
        XCTAssertEqual(children.label, "Everett")
        capture("Cover night editor at maximum text size", app: app)
        let monday = app.buttons["swap-selected-night-2026-11-23"]
        let november = app.buttons["swap-selected-night-2026-11-24"]
        let dates = app.scrollViews["swap-selected-dates-scroll"]
        reveal(monday, in: dates)
        let mondayBounds = monday.frame
        XCTAssertGreaterThan(mondayBounds.width, dates.frame.width * 0.75)
        reveal(november, in: dates)
        XCTAssertEqual(mondayBounds.minX, november.frame.minX, accuracy: 1)
        XCTAssertEqual(mondayBounds.width, november.frame.width, accuracy: 1)
        november.tap()
        XCTAssertTrue(november.exists && !november.isSelected)
        XCTAssertEqual(checkedCount.label, "9 nights selected")
        november.tap()
        XCTAssertTrue(november.isSelected)
        november.tap()
        let last = app.buttons["swap-selected-night-2026-12-11"]
        for _ in 0..<6 where !last.exists || !last.isHittable || last.frame.maxY > dates.frame.maxY {
            dates.swipeUp()
        }
        XCTAssertTrue(last.isHittable && last.isSelected)
        XCTAssertLessThanOrEqual(last.frame.maxY, dates.frame.maxY + 1)
        XCTAssertTrue(cancel.isHittable && done.isHittable)
        capture("Last month in the cover night editor at maximum text size", app: app)
        cancel.tap()
        XCTAssertTrue(app.buttons["swap-night-2026-12-11"].isSelected)
        XCTAssertEqual(count.label, "10 cover nights selected")

        more.tap()
        reveal(november, in: dates)
        XCTAssertTrue(november.isSelected)
        november.tap()
        app.buttons["swap-selected-done"].tap()
        XCTAssertTrue(app.buttons["swap-night-2026-12-11"].isSelected)
        XCTAssertEqual(count.label, "9 cover nights selected")
        XCTAssertTrue(forward.isHittable && forward.isEnabled)
    }

}
