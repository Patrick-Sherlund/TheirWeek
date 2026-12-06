import XCTest
import Vision

final class CalendarFlowTests: XCTestCase {
    private func launch(_ scope: String = UUID().uuidString, joined: Bool = false, november: Bool = false,
                        pendingCustody: String? = nil, pickup: Bool = false,
                        largeText: Bool = false, eventSiblings: Bool = false, siblingStay: String? = nil,
                        singleParent: Bool = false, calendarNow: String? = nil, asCoParent: Bool = false,
                        weekCase: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["TW_TEST_RUN"] = scope
        app.launchEnvironment["TW_TEST_SKIP_SETUP"] = "1"
        if joined || (november && !eventSiblings) || pendingCustody != nil { app.launchEnvironment["TW_TEST_JOINED_FAMILY"] = "1" }
        if eventSiblings { app.launchEnvironment["TW_TEST_EVENT_SIBLINGS"] = "1" }
        if singleParent { app.launchEnvironment["TW_TEST_SINGLE_PARENT"] = "1" }
        if november { app.launchEnvironment["TW_TEST_CALENDAR_NOVEMBER"] = "1" }
        if pickup { app.launchEnvironment["TW_TEST_CALENDAR_PICKUP"] = "1" }
        app.launchEnvironment["TW_TEST_SIBLING_STAY"] = siblingStay
        app.launchEnvironment["TW_TEST_WEEK_CASE"] = weekCase
        app.launchEnvironment["TW_TEST_CALENDAR_NOW"] = calendarNow
        if asCoParent { app.launchEnvironment["TW_TEST_SWAP_RECIPIENT"] = "1" }
        if largeText { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launchEnvironment["TW_TEST_PENDING_CUSTODY"] = pendingCustody
        app.launchCalendar()
        return app
    }

    private func bringIntoView(_ control: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<6 {
            if control.exists && control.isHittable { return }
            app.swipeUp()
        }
    }

    /// Compare the displayed draft with that exact persisted request under each fixture account.
    private func compareSubmittedReview(_ name: String, cover: [String], returns: [String], in app: XCUIApplication,
                                        sender: String = "Patrick", recipient: String = "Alexis") {
        continueAfterFailure = false
        let scroll = app.scrollViews["swap-review-scroll"]
        let disclosure = app.buttons["swap-review-disclosure"]
        let all = scroll.descendants(matching: .any)
        let ranges = all.matching(NSPredicate(format: "identifier BEGINSWITH 'swap-review-range-'"))
        let nights = (cover + returns).sorted()
        if disclosure.value as? String == "Expanded" { disclosure.tap() }

        // Check the actual dates beneath each receiving caregiver and compare the
        // entire card's geometry, independent of the status content above it.
        func exchangeFrames() -> [String: CGRect] {
            let condition = all["swap-review-condition"].firstMatch
            XCTAssertEqual(all.matching(identifier: "swap-review-condition").count, 1)
            XCTAssertEqual(condition.label, "If accepted")
            XCTAssertFalse(all.matching(NSPredicate(format: "identifier BEGINSWITH 'swap-review-current-'")).firstMatch.exists)
            let firstHeading = all["swap-review-transfer-return"].firstMatch
            let secondHeading = all["swap-review-transfer-cover"].firstMatch
            XCTAssertLessThan(firstHeading.frame.maxY, secondHeading.frame.minY)

            let originY = condition.frame.minY
            let bands = ranges.allElementsBoundByIndex
            var result = [String: CGRect]()
            for (title, caregiver, dates) in [(firstHeading, sender, returns), (secondHeading, recipient, cover)] {
                let count = dates.count == 1 ? "1 night" : "\(dates.count) nights"
                XCTAssertEqual(title.label, caregiver + " gets " + count)
                let matching = bands.filter { dates.contains(String($0.identifier.suffix(10))) }
                guard let first = matching.first else {
                    XCTFail("Expected visible dates beneath " + title.label)
                    return result
                }
                XCTAssertEqual(first.frame.minX, title.frame.minX, accuracy: 1)
                for band in matching {
                    let rect = band.frame
                    XCTAssertGreaterThanOrEqual(rect.minY, title.frame.maxY - 1)
                    if caregiver == sender { XCTAssertLessThanOrEqual(rect.maxY, secondHeading.frame.minY + 1) }
                    result[band.identifier] = rect.offsetBy(dx: 0, dy: -originY)
                }
            }
            return result
        }
        func reveal(_ target: XCUIElement, below header: XCUIElement, above bottom: CGFloat, forTap: Bool) {
            let top = max(header.frame.maxY, scroll.frame.minY) + 8
            let limit = min(bottom, scroll.frame.maxY - 8)
            guard limit > top else {
                XCTFail("No scrollable space above the actions for " + target.identifier)
                return
            }
            let midpoint = (top + limit) / 2
            let screen = app.coordinate(withNormalizedOffset: .zero)
            let x = scroll.frame.minX + 8
            for _ in 0..<20 {
                let y = target.frame.midY
                if y >= top && y <= limit && (!forTap || target.isHittable) { break }
                // Keep the whole gesture in the scrollable gutter above the pinned actions.
                let distance = min((limit - top) * 0.7, abs(y - midpoint)) * (y > midpoint ? 1 : -1)
                let from = screen.withOffset(CGVector(dx: x, dy: midpoint + distance / 2))
                let to = screen.withOffset(CGVector(dx: x, dy: midpoint - distance / 2))
                from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.5)
            }
            if forTap { XCTAssertTrue(target.isHittable, target.identifier) }
            XCTAssertTrue((top...limit).contains(target.frame.midY), target.identifier)
        }
        func captureDatesIfOffscreen(_ role: String, header: XCUIElement, bottom: CGFloat) {
            let firstRange = ranges.firstMatch
            if firstRange.frame.midY > bottom {
                reveal(firstRange, below: header, above: bottom, forTap: false)
                capture(name + " - " + role + " dates", in: app)
            }
        }
        XCTAssertFalse(exchangeFrames().isEmpty)
        let childLine = app.staticTexts["swap-review-children"].label
            .replacingOccurrences(of: ", and ", with: " & ")
            .replacingOccurrences(of: " and ", with: " & ")
        capture(name + " - Draft", in: app)
        let send = app.buttons["swap-review-send"]
        captureDatesIfOffscreen("Draft", header: app.navigationBars["Review swap"], bottom: send.frame.minY - 12)
        send.tap()
        XCTAssertTrue(app.navigationBars["Review swap"].waitForNonExistence(timeout: 8))
        app.openHomeTab()
        let pending = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'home-request-'"))
        bringIntoView(pending.firstMatch, in: app)
        XCTAssertTrue(pending.firstMatch.exists)
        guard let requestID = pending.allElementsBoundByIndex.first(where: {
            $0.label.hasPrefix("Night swap") && $0.label.contains("Waiting for " + recipient) && $0.label.contains(sender + " asks for")
        })?.identifier else {
            XCTFail("Could not reopen the submitted exchange: " + name)
            return
        }
        let originallyRecipient = app.launchEnvironment["TW_TEST_SWAP_RECIPIENT"] == "1"
        for viewingAsRecipient in [false, true] {
            if viewingAsRecipient {
                app.terminate()
                app.launchEnvironment["TW_TEST_SWAP_RECIPIENT"] = originallyRecipient ? nil : "1"
                app.launchCalendar()
                app.openHomeTab()
            }
            let request = app.buttons[requestID]
            bringIntoView(request, in: app)
            request.tap()
            XCTAssertTrue(app.navigationBars["Swap request"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons[viewingAsRecipient ? "schedule-request-approve" : "schedule-request-withdraw"].exists)
            XCTAssertEqual(app.staticTexts["schedule-request-children"].label, childLine)
            let pendingDisclosure = app.buttons["swap-review-details"]
            XCTAssertEqual(pendingDisclosure.label, "Night-by-night changes")
            let elements = app.descendants(matching: .any)
            for (side, parent, dates) in [("return", sender, returns), ("cover", recipient, cover)] {
                let count = dates.count == 1 ? "1 night" : "\(dates.count) nights"
                XCTAssertEqual(app.staticTexts["swap-review-count-" + side].label, count)
                let cells = elements.matching(NSPredicate(format: "identifier BEGINSWITH %@", "swap-review-date-" + side + "-"))
                XCTAssertEqual(cells.allElementsBoundByIndex.map(\.identifier), dates.sorted().map { "swap-review-date-" + side + "-" + $0 })
                XCTAssertTrue(cells.allElementsBoundByIndex.allSatisfy { $0.label.contains(parent + " gets this night") })
            }
            let role = viewingAsRecipient ? "Recipient" : "Sender"
            capture(name + " - " + role, in: app)
            bringIntoView(pendingDisclosure, in: app)
            pendingDisclosure.tap()
            let details = elements.matching(NSPredicate(format: "identifier BEGINSWITH 'swap-review-night-'"))
            XCTAssertEqual(details.allElementsBoundByIndex.map(\.identifier), nights.map { "swap-review-night-" + $0 })
            for key in nights {
                let label = details["swap-review-night-" + key].label
                let current = cover.contains(key) ? sender : recipient
                let proposed = cover.contains(key) ? recipient : sender
                XCTAssertTrue(label.contains(proposed + " if accepted. Scheduled with " + current), label)
            }
            if nights.count == 24, let lastKey = nights.last {
                let finalRow = details["swap-review-night-" + lastKey]
                bringIntoView(finalRow, in: app)
                XCTAssertTrue(finalRow.isHittable)
                capture(name + " - " + role + " final night", in: app)
            }
            app.buttons["schedule-request-close"].tap()
        }
    }

    private func stayHeading(_ caregiver: String, children: [String], in app: XCUIApplication) -> XCUIElement {
        let matches = app.dayStayHeadings.matching(NSPredicate(format: "label BEGINSWITH %@", "With " + caregiver + ","))
        if children.count == 1, let child = children.first {
            let segments = app.segmentedControls["calendar-stay-child-picker"]
            let menu = app.buttons["calendar-stay-child-picker"]
            let segment = segments.buttons[child]
            if (segment.exists && segment.isSelected) || (menu.exists && menu.value as? String == child) {
                return matches.firstMatch
            }
        }
        return matches.matching(NSPredicate(format: "value == %@", "For " + children.formatted(.list(type: .and)))).firstMatch
    }

    private func dayAdjust(_ app: XCUIApplication, children: [String]? = nil) -> XCUIElement {
        let actions = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-adjust-'"))
        guard let children else { return actions.firstMatch }
        return actions.matching(NSPredicate(format: "value == %@", children.formatted(.list(type: .and)))).firstMatch
    }

    private func verifySentSwap(to recipient: String, in app: XCUIApplication) {
        let confirmation = app.staticTexts["swap-sent-confirmation"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        guard let feedback = try? confirmation.snapshot() else {
            XCTFail("Could not capture the sent confirmation")
            return
        }
        XCTAssertEqual(feedback.label, "Swap request sent to " + recipient)
        let tabBar = app.tabBars.firstMatch
        if tabBar.exists && tabBar.isHittable {
            XCTAssertEqual(feedback.frame.midX, tabBar.frame.midX, accuracy: 1)
            XCTAssertEqual(tabBar.frame.minY - feedback.frame.maxY, 12, accuracy: 1)
        }
        XCTAssertFalse(app.navigationBars["Swap request"].exists)
        XCTAssertFalse(app.navigationBars["Review swap"].exists)
    }

    private func dayKey(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "calendar-day-%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    func testFamilyMidnightMovesTodayAndKeepsSelectedChildAndDate() {
        continueAfterFailure = false
        // The UTC date is already Thursday while it is still Wednesday in Chicago.
        let app = launch(november: true, siblingStay: "november-today", calendarNow: "2026-11-19T05:59:35Z")
        let wednesday = app.buttons["calendar-day-2026-11-18"]
        let thursday = app.buttons["calendar-day-2026-11-19"]
        XCTAssertTrue(wednesday.label.contains("Today"))
        chooseCalendarChild("Everett", in: app)
        wednesday.tap()
        app.buttons["calendar-day-close"].tap()
        let rollover = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "Today"), object: thursday)
        XCTAssertEqual(XCTWaiter.wait(for: [rollover], timeout: 32), .completed)
        XCTAssertFalse(wednesday.label.contains("Today"))
        XCTAssertTrue(wednesday.isSelected)
        XCTAssertFalse(thursday.isSelected)
        XCTAssertEqual(app.buttons["calendar-child-picker"].value as? String, "Everett")
    }

    func testPastCaregiverContrastStopsAtTodayAndAtMonthBoundaries() throws {
        continueAfterFailure = false
        let app = launchNovemberToday(now: "2026-11-27T21:00:00Z")
        func band(_ date: String, rgb: (Int, Int, Int)) throws -> CGRect {
            try pixelBounds(in: app.buttons["calendar-day-" + date]) { r, g, b in
                abs(r - rgb.0) <= 1 && abs(g - rgb.1) <= 1 && abs(b - rgb.2) <= 1
            }
        }
        let blue = (65, 96, 135)
        let green = (70, 110, 82)
        let past = app.buttons["calendar-day-2026-11-24"]
        let today = app.buttons["calendar-day-2026-11-27"]
        let tomorrow = app.buttons["calendar-day-2026-11-28"]
        let mutedBlue = try band("2026-11-24", rgb: (47, 59, 75))
        _ = try band("2026-11-26", rgb: (52, 63, 56))
        let incoming = try band("2026-11-27", rgb: blue)
        XCTAssertEqual(incoming.width, today.frame.width, accuracy: 1)
        XCTAssertEqual(mutedBlue.height, incoming.height, accuracy: 1)
        // The 23rd/24th and 27th/28th share their respective caregiver color.
        let pastDivider = try pixelBounds(in: past, horizontalRange: 0..<2) { r, _, b in
            (51..<90).contains(r) && b > r + 12
        }
        let futureDivider = try pixelBounds(in: tomorrow, horizontalRange: 0..<2) { r, _, b in
            r > 105 && b > r + 12
        }
        XCTAssertEqual(futureDivider.height, incoming.height / 3, accuracy: 1)
        XCTAssertEqual(futureDivider.midY, incoming.midY, accuracy: 1)
        XCTAssertEqual(pastDivider.height, futureDivider.height, accuracy: 1)
        let closure = closureBand(from: "2026-11-23", through: "2026-11-27", in: app)
        XCTAssertEqual(closure.frame.minX, app.buttons["calendar-day-2026-11-23"].frame.minX, accuracy: 1)
        XCTAssertEqual(closure.frame.maxX, app.buttons["calendar-day-2026-11-27"].frame.maxX, accuracy: 1)
        app.buttons["Previous month"].tap()
        _ = try band("2026-10-31", rgb: blue)
        app.buttons["Next month"].tap()
        app.buttons["Next month"].tap()
        _ = try band("2026-12-01", rgb: green)
    }

    func testOpenDatePickerMovesTodayAtFamilyMidnightWithoutChangingEndpoints() {
        continueAfterFailure = false
        let app = launchNovemberToday(now: "2026-11-29T05:59:35Z", fixture: "event-dates")
        app.buttons["calendar-day-2026-11-27"].tap()
        eventRow("Thanksgiving Break", in: app).tap()
        let calendar = openDateRange(in: app)
        let saturday = calendarDate("November", 28, in: calendar)
        let sunday = calendarDate("November", 29, in: calendar)
        XCTAssertTrue(saturday.label.contains("Today"))
        saturday.tap()
        XCTAssertTrue(saturday.isSelected)
        let rollover = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "Today"), object: sunday)
        XCTAssertEqual(XCTWaiter.wait(for: [rollover], timeout: 32), .completed)
        XCTAssertFalse(saturday.label.contains("Today"))
        XCTAssertTrue(saturday.isSelected)
        XCTAssertFalse(sunday.isSelected)
        XCTAssertEqual(app.buttons["event-range-end"].value as? String, "Nov 28")
    }

    func testFourWeekMonthKeepsTheSameOrdinaryRowRhythm() {
        let app = launch(joined: true, calendarNow: "2026-02-18T18:00:00Z")
        let sundays = [1, 8, 15, 22].map { app.buttons[String(format: "calendar-day-2026-02-%02d", $0)] }
        for (first, second) in zip(sundays, sundays.dropFirst()) {
            XCTAssertEqual(second.frame.midY - first.frame.midY, 45, accuracy: 1)
            XCTAssertGreaterThanOrEqual(first.frame.height, 44)
        }
        XCTAssertTrue(app.buttons["calendar-day-2026-02-28"].exists)
        XCTAssertFalse(app.buttons["calendar-day-2026-02-29"].exists)
    }

    func testChangingDisplayTimeZoneKeepsTheSelectedCivilDate() {
        continueAfterFailure = false
        let app = launch(november: true, siblingStay: "device-time-zone", calendarNow: "2026-11-19T06:30:00Z")
        let wednesday = app.buttons["calendar-day-2026-11-18"]
        let thursday = app.buttons["calendar-day-2026-11-19"]
        XCTAssertTrue(thursday.label.contains("Today"))
        thursday.tap()
        app.buttons["calendar-day-close"].tap()
        // All children use Chicago. Avery’s saved device schedule uses Los Angeles.
        chooseCalendarChild("Avery", in: app)
        XCTAssertTrue(wednesday.label.contains("Today"))
        XCTAssertFalse(thursday.label.contains("Today"))
        XCTAssertTrue(thursday.isSelected)
        app.buttons["calendar-mode-week"].tap()
        let weekWednesday = app.buttons["week-date-2026-11-18"]
        let weekThursday = app.buttons["week-date-2026-11-19"]
        XCTAssertTrue((weekWednesday.value as? String ?? "").contains("Today"))
        XCTAssertFalse((weekThursday.value as? String ?? "").contains("Today"))
        XCTAssertTrue(weekThursday.isSelected)
        app.buttons["calendar-child-picker"].tap()
        app.buttons["All children"].tap()
        XCTAssertFalse((weekWednesday.value as? String ?? "").contains("Today"))
        XCTAssertTrue((weekThursday.value as? String ?? "").contains("Today"))
        XCTAssertTrue(weekThursday.isSelected)
        app.buttons["calendar-mode-month"].tap()
        XCTAssertTrue(thursday.label.contains("Today"))
        XCTAssertTrue(thursday.isSelected)
    }

    @MainActor
    func testForegroundAfterMonthEndKeepsViewedMonthAndSelection() async throws {
        continueAfterFailure = false
        let app = launch(joined: true, calendarNow: "2026-12-01T05:59:40Z")
        let lastDay = app.buttons["calendar-day-2026-11-30"]
        let selected = app.buttons["calendar-day-2026-11-19"]
        XCTAssertTrue(lastDay.label.contains("Today"))
        let picker = app.buttons["calendar-child-picker"]
        picker.tap()
        app.buttons["Sam"].tap()
        selected.tap()
        app.buttons["calendar-day-close"].tap()
        XCUIDevice.shared.press(.home)
        // Allow the advancing test clock to cross Chicago midnight while the app is in the background.
        try await Task.sleep(for: .seconds(21))
        app.activate()
        XCTAssertTrue(app.staticTexts["November 2026"].waitForExistence(timeout: 5))
        XCTAssertTrue(selected.isSelected)
        XCTAssertEqual(picker.value as? String, "Sam")
        XCTAssertFalse(lastDay.label.contains("Today"))
        app.buttons["Next month"].tap()
        XCTAssertTrue(app.buttons["calendar-day-2026-12-01"].label.contains("Today"))
    }

    private func eventRow(_ title: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-event-' AND label BEGINSWITH %@", title)).firstMatch
    }

    private func closureBand(from start: String, through end: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "calendar-break-" + start + "-" + end + "-")).firstMatch
    }

    private func renderedLabel(_ element: XCUIElement) throws -> String {
        let image = try XCTUnwrap(element.screenshot().image.cgImage)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    }

    private func createDecemberClosure(_ name: String, dates: ClosedRange<Int>, in app: XCUIApplication) {
        app.buttons["Next month"].tap()
        app.buttons[String(format: "calendar-day-2026-12-%02d", dates.lowerBound)].tap()
        app.buttons["calendar-day-add-event"].tap()
        let title = app.textFields["Event title"]
        title.typeText(name + "\n")
        app.switches["All day"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        let closure = app.switches["School closure"].firstMatch
        bringIntoView(closure, in: app)
        closure.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(title.value as? String, name)
        let calendar = openDateRange(in: app)
        calendarDate("December", dates.lowerBound, in: calendar).tap()
        calendarDate("December", dates.upperBound, in: calendar).tap()
        app.buttons["event-range-done"].tap()
        openChildrenPicker(in: app)
        app.buttons["Riley"].tap()
        submitPicker(in: app)
        app.buttons["Save"].tap()
        XCTAssertTrue(eventRow(name, in: app).waitForExistence(timeout: 5))
        app.buttons["calendar-day-close"].tap()
    }

    func testClosureLabelAdaptsIndependentlyToEachWeeksDateSpan() throws {
        let app = launch(november: true, eventSiblings: true, siblingStay: "pine-hill")
        let title = "Pine Hill Winter Break"
        createDecemberClosure(title, dates: 5...15, in: app)
        let saturday = closureBand(from: "2026-12-05", through: "2026-12-05", in: app)
        let fullWeek = closureBand(from: "2026-12-06", through: "2026-12-12", in: app)
        let threeDays = closureBand(from: "2026-12-13", through: "2026-12-15", in: app)
        for band in [saturday, fullWeek, threeDays] {
            XCTAssertEqual(band.label, title)
            XCTAssertTrue((band.value as? String)?.contains("Everett and Julan") == true)
        }
        let narrow = try renderedLabel(saturday)
        XCTAssertTrue(narrow.contains("2/3"), narrow)
        let wide = try renderedLabel(fullWeek)
        XCTAssertTrue(wide.contains(title) && wide.contains("Everett") && wide.contains("Julan"), wide)
        let partial = try renderedLabel(threeDays)
        XCTAssertTrue(partial.contains("Pine") && partial.contains("2 of 3"), partial)
        capture("Closure across one, seven and three date columns", in: app)

        app.terminate()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue]
        app.launchCalendar()
        app.buttons["Next month"].tap()
        bringIntoView(saturday, in: app)
        XCTAssertTrue(try renderedLabel(saturday).contains("2/3"))
        bringIntoView(fullWeek, in: app)
        let enlarged = try renderedLabel(fullWeek)
        XCTAssertTrue(enlarged.contains("Pine") && enlarged.contains("2 of 3"), enlarged)
        XCTAssertEqual(fullWeek.label, title)
        XCTAssertTrue((fullWeek.value as? String)?.contains("Everett and Julan") == true)
    }

    private func capture(_ name: String, in app: XCUIApplication) {
        let picture = XCTAttachment(screenshot: app.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }

    private func launchNovemberToday(mode: String = "Dark", split: Bool = false, largeText: Bool = false,
                                     now: String = "2026-11-18T18:00:00Z", fixture: String = "november-today",
                                     localeIdentifier: String? = nil, twoBreaks: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        let family = UUID()
        app.launchEnvironment = ["TW_TEST_RUN": family.uuidString, "TW_TEST_JOINED_FAMILY": "1",
                                 "TW_TEST_SKIP_SETUP": "1", "TW_TEST_CALENDAR_NOVEMBER": "1",
                                 "TW_TEST_SIBLING_STAY": fixture, "TW_TEST_CALENDAR_NOW": now]
        if split { app.launchEnvironment["TW_TEST_SIBLING_SPLIT"] = "1" }
        if twoBreaks { app.launchEnvironment["TW_TEST_TWO_NOVEMBER_BREAKS"] = "1" }
        let size: UIContentSizeCategory = largeText ? .accessibilityExtraExtraExtraLarge : .large
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", size.rawValue]
        if let localeIdentifier { app.launchArguments += ["-AppleLocale", localeIdentifier] }
        for suffix: UInt8 in [1, 3] {
            var bytes = family.uuid
            bytes.15 ^= suffix
            let key = "-appearance." + UUID(uuid: bytes).uuidString.lowercased()
            app.launchArguments += [key + ".mode", mode]
            if fixture == "event-dates" { app.launchArguments += [key + ".dark", "blue"] }
        }
        app.launchCalendar()
        return app
    }

    private func captureToday(_ name: String, in app: XCUIApplication) {
        let picture = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }

    func testSaturdayTodayMovesToSundayWithoutMovingSchoolBreaks() throws {
        continueAfterFailure = false
        for theme in ["Dark", "Light"] {
            let app = launchNovemberToday(mode: theme, now: "2026-11-29T05:59:46Z", fixture: "event-dates", twoBreaks: true)
            let days = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-2026-11-'"))
            let current = days.matching(NSPredicate(format: "label CONTAINS[c] 'Today'"))
            let friday = app.buttons["calendar-day-2026-11-27"]
            let saturday = app.buttons["calendar-day-2026-11-28"]
            let sunday = app.buttons["calendar-day-2026-11-29"]
            XCTAssertTrue(saturday.waitForExistence(timeout: 6))
            XCTAssertEqual(current.firstMatch.identifier, saturday.identifier)
            XCTAssertEqual(current.count, 1)
            XCTAssertTrue(saturday.label.contains("Patrick"), saturday.label)
            let thanksgiving = closureBand(from: "2026-11-23", through: "2026-11-27", in: app)
            let otherBreak = closureBand(from: "2026-11-24", through: "2026-11-28", in: app)
            XCTAssertEqual(thanksgiving.label, "Thanksgiving Break")
            XCTAssertEqual(otherBreak.label, "Anotha break")
            let elements = [friday, saturday, sunday, thanksgiving, otherBreak]
            let beforeMidnight = elements.map(\.frame)
            let unchangedNeighbor = friday.screenshot().pngRepresentation
            captureToday("calendar-nov-28-" + theme.lowercased(), in: app)
            let rollover = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "Today"), object: sunday)
            XCTAssertEqual(XCTWaiter.wait(for: [rollover], timeout: 23), .completed)
            XCTAssertEqual(current.firstMatch.identifier, sunday.identifier)
            XCTAssertEqual(current.count, 1)
            XCTAssertTrue(sunday.label.contains("Alexis"), sunday.label)
            XCTAssertEqual(beforeMidnight, elements.map(\.frame))
            XCTAssertEqual(unchangedNeighbor, friday.screenshot().pngRepresentation)
            captureToday("calendar-nov-29-" + theme.lowercased(), in: app)
            app.terminate()
        }
    }

    @MainActor
    func testNovemberTodayAndSelectedMoveIndependently() throws {
        continueAfterFailure = false
        let app = launchNovemberToday()
        let today = app.buttons["calendar-day-2026-11-18"]
        let tomorrow = app.buttons["calendar-day-2026-11-19"]
        let past = app.buttons["calendar-day-2026-11-17"]
        let close = app.buttons["calendar-day-close"]
        XCTAssertTrue(today.waitForExistence(timeout: 6))
        XCTAssertTrue(today.label.contains("Today"))
        XCTAssertTrue(today.label.contains("Alexis until") && today.label.contains("then Patrick"), today.label)
        XCTAssertFalse(tomorrow.label.contains("Today") || past.label.contains("Today"))
        for (number, owner) in [(1, "Patrick"), (2, "Alexis"), (3, "Alexis"), (4, "Patrick"), (5, "Patrick"),
                                (6, "Alexis"), (7, "Alexis"), (8, "Alexis"), (9, "Patrick"), (10, "Patrick"),
                                (11, "Alexis"), (12, "Alexis"), (13, "Patrick"), (14, "Patrick"), (15, "Patrick")] {
            let cell = app.buttons[String(format: "calendar-day-2026-11-%02d", number)]
            XCTAssertTrue(cell.label.hasSuffix(owner), cell.label)
        }
        let holiday = app.buttons["calendar-day-2026-11-26"]
        XCTAssertTrue(holiday.label.contains("Thanksgiving, Thanksgiving Break"), holiday.label)
        let closure = closureBand(from: "2026-11-23", through: "2026-11-27", in: app)
        XCTAssertEqual(closure.label, "Thanksgiving Break")
        XCTAssertFalse(app.descendants(matching: .any)["custody-key-split"].exists)

        today.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: today.frame.width / 2, dy: 3)).tap()
        XCTAssertTrue(app.staticTexts["calendar-day-title"].label.contains("Wednesday, November 18"))
        close.tap()
        XCTAssertTrue(today.isSelected)
        let initialFrames = [today.frame, tomorrow.frame, closure.frame]
        capture("calendar-november-18-selected", in: app)
        tomorrow.tap()
        close.tap()
        XCTAssertTrue(tomorrow.isSelected)
        XCTAssertFalse(today.isSelected)
        XCTAssertTrue(today.label.contains("Today"))
        XCTAssertEqual([today.frame, tomorrow.frame, closure.frame], initialFrames)
        capture("calendar-november-19-selected", in: app)
        try checkNovemberSpeech(today, today: true, selected: false, schedule: ["Alexis", "Patrick"])
        try checkNovemberSpeech(tomorrow, today: false, selected: true, schedule: ["Patrick"])
        today.tap()
        close.tap()
        try checkNovemberSpeech(today, today: true, selected: true, schedule: ["Alexis", "Patrick"])

        past.tap()
        close.tap()
        XCTAssertTrue(past.isSelected)
        XCTAssertFalse(today.isSelected || tomorrow.isSelected)
        XCTAssertTrue(today.label.contains("Today"))
        XCTAssertFalse(past.label.contains("Today"))
        let outline = try pixelBounds(in: past) { r, g, b in min(r, g, b) > 223 }
        XCTAssertEqual(outline.width, past.frame.width, accuracy: 1.5)
        capture("Selected past night", in: app)
    }

    @MainActor
    private func checkNovemberSpeech(_ date: XCUIElement, today: Bool, selected: Bool, schedule: [String]) throws {
        if #available(iOS 27, *) {
            let service = XCUIDevice.shared.voiceOverService
            let wasEnabled = service.isEnabled
            defer { if !wasEnabled { try? service.disable() } }
            if !wasEnabled { try service.enable() }
            date.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            let spoken = try service.currentSpeech().utterance
            XCTAssertEqual(spoken.localizedCaseInsensitiveContains("today"), today, spoken)
            XCTAssertEqual(spoken.localizedCaseInsensitiveContains("selected"), selected, spoken)
            for name in schedule { XCTAssertTrue(spoken.contains(name), spoken) }
        }
    }

    @MainActor
    func testWeekSelectionMovesWhileTodayStaysOnNovember29() throws {
        continueAfterFailure = false
        let app = launchNovemberToday(now: "2026-11-29T18:00:00Z", fixture: "weekly-agenda")
        app.buttons["calendar-mode-week"].tap()
        let sunday = app.buttons["week-date-2026-11-29"]
        let monday = app.buttons["week-date-2026-11-30"]
        XCTAssertTrue(sunday.waitForExistence(timeout: 6))
        XCTAssertTrue(sunday.isSelected)
        XCTAssertFalse(monday.isSelected)
        let todaySummary = try XCTUnwrap(sunday.value as? String)
        let mondaySummary = try XCTUnwrap(monday.value as? String)
        XCTAssertTrue(sunday.label.contains("Sunday, November 29"), sunday.label)
        XCTAssertTrue(monday.label.contains("Monday, November 30"), monday.label)
        XCTAssertTrue(todaySummary.contains("Today") && todaySummary.contains("Patrick"), todaySummary)
        XCTAssertTrue(mondaySummary.contains("Patrick"), mondaySummary)
        XCTAssertFalse(mondaySummary.contains("Today"), mondaySummary)

        monday.tap()
        let dayTitle = app.staticTexts["calendar-day-title"]
        XCTAssertTrue(dayTitle.waitForExistence(timeout: 5))
        XCTAssertEqual(dayTitle.label, "Monday, November 30, 2026")
        app.buttons["calendar-day-close"].tap()
        XCTAssertTrue(monday.isSelected)
        XCTAssertFalse(sunday.isSelected)
        XCTAssertEqual(sunday.value as? String, todaySummary)
        XCTAssertEqual(monday.value as? String, mondaySummary)
        let ink = { (r: Int, g: Int, b: Int) in min(r, g, b) > 223 }
        let sundayInk = try pixelBounds(in: sunday, matching: ink)
        let sundayBand = try pixelBounds(in: sunday) { r, g, b in b > r + 25 && b > g + 15 }
        XCTAssertLessThan(sundayInk.minY, sundayBand.minY, "Today belongs above its caregiver band.")
        let mondayOutline = try pixelBounds(in: monday, matching: ink)
        XCTAssertEqual(mondayOutline.width, monday.frame.width, accuracy: 1.5,
                       "Selection should follow the assigned date's entire band.")

        app.buttons["calendar-mode-month"].tap()
        let monthSunday = app.buttons["calendar-day-2026-11-29"]
        let monthMonday = app.buttons["calendar-day-2026-11-30"]
        XCTAssertTrue(monthSunday.label.contains("Today"))
        XCTAssertFalse(monthSunday.isSelected)
        XCTAssertTrue(monthMonday.isSelected)
        XCTAssertFalse(monthMonday.label.contains("Today"))
    }

    func testNovemberSplitUsesTheVisibleChildsActualCaregiver() {
        continueAfterFailure = false
        let app = launchNovemberToday(split: true)
        let today = app.buttons["calendar-day-2026-11-18"]
        XCTAssertTrue(today.waitForExistence(timeout: 6))
        XCTAssertTrue(today.label.contains("Split night") && today.label.contains("Today"), today.label)
        XCTAssertTrue(today.label.contains("Julio, Alexis") && today.label.contains("Everett, Elijah, Jordon"), today.label)
        let key = app.descendants(matching: .any)["custody-key-split"].firstMatch
        XCTAssertTrue(key.exists)
        today.tap()
        let transfers = app.weekHandoffLabelsRestoringDay(on: "2026-11-18")
        XCTAssertTrue(transfers.contains { $0.contains("Patrick picks up") && $0.contains("Everett, Elijah, and Jordon") }, transfers.description)
        app.chooseStayChild("Julio")
        XCTAssertTrue(stayHeading("Alexis", children: ["Julio"], in: app).exists)
        app.buttons["calendar-day-close"].tap()
        XCTAssertTrue(today.isSelected)
        capture("calendar-november-sibling-split", in: app)
        chooseCalendarChild("Julio", in: app)
        XCTAssertFalse(key.exists)
        XCTAssertTrue(today.label.contains("Alexis"))
        XCTAssertFalse(today.label.contains("Split night") || today.label.contains("Patrick"))
        app.buttons["calendar-child-picker"].tap()
        app.buttons["All children"].tap()
        XCTAssertTrue(key.exists && today.label.contains("Split night"))
    }

    func testNovemberTodayAtLargeTypeInLightModeAndSixWeekMonth() throws {
        continueAfterFailure = false
        let app = launchNovemberToday(mode: "Light", largeText: true)
        let today = app.buttons["calendar-day-2026-11-18"]
        bringIntoView(today, in: app)
        // At maximum text size a tall cell can be hittable while its numeral is behind the tab bar.
        let tabBar = app.tabBars.firstMatch
        if tabBar.exists && today.frame.maxY > tabBar.frame.minY {
            app.swipeUp()
        }
        XCTAssertTrue(today.label.contains("Today"))
        let visibleDate = try renderedLabel(today)
        capture("Today marker at maximum text in light mode", in: app)
        XCTAssertTrue(visibleDate.localizedCaseInsensitiveContains("Today"), visibleDate)
        XCTAssertTrue(visibleDate.contains("18"), visibleDate)
        XCTAssertEqual(try renderedLabel(app.buttons["calendar-day-2026-11-19"]), "19")
        today.tap()
        app.buttons["calendar-day-close"].tap()
        XCTAssertTrue(today.isSelected)
        capture("November Today at maximum text in light mode", in: app)
        let next = app.buttons["Next month"]
        for _ in 0..<6 where !next.isHittable { app.swipeDown() }
        next.tap()
        next.tap()
        XCTAssertTrue(app.staticTexts["January 2027"].exists)
        let cells = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-2027-01-'"))
        XCTAssertEqual(cells.count, 31)
        XCTAssertEqual(cells.matching(NSPredicate(format: "label CONTAINS[c] 'Today'")).count, 0)
        let rows = Set(cells.allElementsBoundByIndex.map { Int($0.frame.midY.rounded()) })
        XCTAssertEqual(rows.count, 6)
        let last = app.buttons["calendar-day-2027-01-31"]
        bringIntoView(last, in: app)
        XCTAssertTrue(last.isHittable)
    }

    /// Measure rendered outlines and fills in cell-local points, independent of screen scale.
    private func pixelBounds(in cell: XCUIElement, horizontalRange: Range<CGFloat>? = nil,
                             matching: (Int, Int, Int) -> Bool) throws -> CGRect {
        let image = try XCTUnwrap(cell.screenshot().image.cgImage)
        let context = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height,
                                              bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                              space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        let frame = cell.frame
        let scale = CGFloat(image.width) / frame.width
        let xRange = horizontalRange.map { range in
            let pixels = Int((range.lowerBound * scale).rounded(.up))..<Int((range.upperBound * scale).rounded(.up))
            return pixels.clamped(to: 0..<image.width)
        } ?? (0..<image.width)
        var bounds = CGRect.null
        for y in 0..<image.height {
            for x in xRange {
                let index = (y * image.width + x) * 4
                if matching(Int(bytes[index]), Int(bytes[index + 1]), Int(bytes[index + 2])) {
                    bounds = bounds.union(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
        }
        XCTAssertFalse(bounds.isNull, "Expected visible pixels in " + cell.label)
        return bounds.applying(CGAffineTransform(scaleX: frame.width / CGFloat(image.width),
                                                 y: frame.height / CGFloat(image.height)))
    }

    func testSelectedDateFollowsTheCapsuleAndSplitNightShapes() throws {
        let app = launch(november: true, siblingStay: "december-split")
        let first = app.buttons["calendar-day-2026-12-01"]
        let split = app.buttons["calendar-day-2026-12-02"]
        let close = app.buttons["calendar-day-close"]
        for mode in ["Light", "Dark"] {
            app.openFamilySettings()
            if !app.buttons["Accent color"].exists { app.buttons["Appearance"].tap() }
            bringIntoView(app.buttons[mode], in: app)
            app.buttons[mode].tap()
            app.tabBars.buttons["Calendar"].tap()
            if first.exists { app.buttons["Previous month"].tap() }

            let ink: (Int, Int, Int) -> Bool = { r, g, b in
                mode == "Light" ? max(r, g, b) < 32 : min(r, g, b) > 223
            }
            let neutral = app.buttons["calendar-day-2026-11-01"]
            neutral.tap()
            close.tap()
            let neutralRing = try pixelBounds(in: neutral, matching: ink)
            XCTAssertEqual(neutralRing.width, neutralRing.height, accuracy: 1)
            app.buttons["Next month"].tap()
            let startingFrames = [first.frame, split.frame]
            let blueFill = try pixelBounds(in: first) { r, g, b in b > r + 15 && b > g + 7 }
            first.tap()
            close.tap()
            XCTAssertTrue(first.isSelected)
            capture("Standalone December 1 capsule in " + mode, in: app)
            split.tap()
            close.tap()
            XCTAssertTrue(split.isSelected)
            XCTAssertFalse(first.isSelected)
            let ring = try pixelBounds(in: split, matching: ink)
            let underlines = try pixelBounds(in: split) { r, g, b in b > r + 20 || g > r + 15 }
            XCTAssertEqual(ring.width, ring.height, accuracy: 1)
            XCTAssertLessThan(ring.maxY + 0.5, underlines.minY)

            first.tap()
            close.tap()
            let outline = try pixelBounds(in: first, matching: ink)
            for (actual, expected) in [(outline.minX, blueFill.minX), (outline.maxX, blueFill.maxX),
                                       (outline.minY, blueFill.minY), (outline.maxY, blueFill.maxY)] {
                XCTAssertEqual(actual, expected, accuracy: 1, "Standalone outline should trace the filled day")
            }
            XCTAssertEqual([first.frame, split.frame], startingFrames)

            chooseCalendarChild("Everett", in: app)
            let adjacent = app.buttons["calendar-day-2026-12-03"]
            // The outline replaces the neighbor's leading hairline. Its interior must stay identical.
            func neighborInterior() throws -> Data {
                let image = try XCTUnwrap(adjacent.screenshot().image.cgImage)
                let edge = ceil(CGFloat(image.width) / adjacent.frame.width)
                let interior = CGRect(x: edge, y: 0, width: CGFloat(image.width) - edge, height: CGFloat(image.height))
                let crop = try XCTUnwrap(image.cropping(to: interior))
                return try XCTUnwrap(UIImage(cgImage: crop).pngData())
            }
            let neighbor = try neighborInterior()
            split.tap()
            close.tap()
            XCTAssertEqual(try neighborInterior(), neighbor)
            let bandOutline = try pixelBounds(in: split, matching: ink)
            XCTAssertEqual(bandOutline.width, split.frame.width, accuracy: 1.5)
            app.buttons["calendar-child-picker"].tap()
            app.buttons["All children"].tap()
        }
    }

    func testDecemberSplitRunsWrapAndSwappingChildrenUpdatesDayDetails() {
        let app = launch(november: true, siblingStay: "december-split")
        app.openFamilySettings()
        app.buttons["Appearance"].tap()
        bringIntoView(app.buttons["Dark"], in: app)
        app.buttons["Dark"].tap()
        app.tabBars.buttons["Calendar"].tap()
        app.buttons["Next month"].tap()
        XCTAssertTrue(app.staticTexts["December 2026"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["calendar-child-picker"].value as? String, "All children")
        func cell(_ day: Int) -> XCUIElement {
            app.buttons[String(format: "calendar-day-2026-12-%02d", day)]
        }
        for day in 2...7 {
            XCTAssertTrue(cell(day).label.contains("Split night"))
            XCTAssertTrue(cell(day).label.contains("Everett, Patrick"))
            XCTAssertTrue(cell(day).label.contains("Julio, Alexis"))
        }
        XCTAssertFalse(cell(8).label.contains("Split night"))
        for day in 8...12 {
            XCTAssertEqual(cell(day).label.contains("Winter concert"), day == 10)
            XCTAssertEqual(cell(day).label.contains("School break"), (9...11).contains(day))
        }
        capture("December split-night underlines", in: app)

        let close = app.buttons["calendar-day-close"]
        cell(8).tap()
        XCTAssertTrue(app.staticTexts["calendar-day-title"].waitForExistence(timeout: 5))
        let strips = app.descendants(matching: .any).matching(identifier: "calendar-stay-dates")
        XCTAssertEqual(strips.count, 1)
        for (child, range) in [("Everett", "Tuesday, December 8 through Thursday, December 10"),
                               ("Julio", "Wednesday, December 2 through Tuesday, December 8")] {
            app.chooseStayChild(child)
            XCTAssertTrue(stayHeading("Alexis", children: [child], in: app).exists)
            XCTAssertTrue(strips.matching(NSPredicate(format: "label CONTAINS %@", range)).firstMatch.exists)
        }
        close.tap()
        for (day, withYou, withAlexis) in [(10, "Julio", "Everett"), (11, "Everett", "Julio")] {
            let date = cell(day)
            bringIntoView(date, in: app)
            date.tap()
            app.chooseStayChild(withYou)
            XCTAssertTrue(stayHeading("Patrick", children: [withYou], in: app).waitForExistence(timeout: 5))
            app.chooseStayChild(withAlexis)
            XCTAssertTrue(stayHeading("Alexis", children: [withAlexis], in: app).exists)
            capture("December \(day) split-night Day details", in: app)
            close.tap()
            XCTAssertTrue(date.isSelected)
            if day == 10 { capture("December 10 selected split night", in: app) }
        }
        chooseCalendarChild("Everett", in: app)
        XCTAssertFalse(cell(10).label.contains("Split night"))
        XCTAssertFalse(app.descendants(matching: .any)["custody-key-split"].firstMatch.exists)
    }

    func testCalendarTitleStaysVisibleAcrossChildMonthStayAndTabChanges() {
        let app = launch(november: true, siblingStay: "split-night")
        let title = app.staticTexts["Calendar"].firstMatch
        let next = app.buttons["Next month"]
        let picker = app.buttons["calendar-child-picker"]
        let split = app.buttons["calendar-day-2026-11-26"]
        XCTAssertTrue(next.waitForExistence(timeout: 8))
        XCTAssertTrue(title.isHittable)
        XCTAssertEqual(app.buttons.matching(identifier: "calendar-child-picker").count, 1)
        XCTAssertEqual(picker.value as? String, "All children")
        XCTAssertGreaterThanOrEqual(picker.frame.minY, title.frame.maxY - 1)
        XCTAssertLessThan(picker.frame.maxY, app.staticTexts["November 2026"].frame.minY)
        XCTAssertTrue(split.label.localizedCaseInsensitiveContains("split night"), split.label)
        XCTAssertTrue(app.descendants(matching: .any)["custody-key-split"].firstMatch.exists)
        for day in 22...28 {
            let cell = app.buttons["calendar-day-2026-11-\(day)"]
            XCTAssertEqual(cell.label.contains("School break"), (23...27).contains(day), cell.label)
        }
        capture("Calendar header light", in: app)

        split.tap()
        let ownGroup = stayHeading("Patrick", children: ["Everett", "Elijah", "Jordon"], in: app)
        let otherGroup = stayHeading("Alexis", children: ["Julio"], in: app)
        XCTAssertTrue(ownGroup.waitForExistence(timeout: 5))
        XCTAssertFalse(otherGroup.exists)
        for children in ["Everett, Elijah, Jordon", "Julio"] {
            app.chooseStayChild(children.components(separatedBy: ", ")[0])
            let action = dayAdjust(app, children: children.components(separatedBy: ", "))
            bringIntoView(action, in: app)
            action.tap()
            let requested = app.buttons["swap-children"]
            requested.tap()
            for name in ["Everett", "Elijah", "Jordon", "Julio"] {
                checkChild(name, selected: children.components(separatedBy: ", ").contains(name), in: app)
            }
            submitPicker(in: app)
            let back = app.buttons["swap-back"]
            XCTAssertEqual(back.label, "Back to Day")
            back.tap()
            XCTAssertTrue(app.staticTexts["calendar-day-title"].label.contains("November 26"))
        }
        let thanksgiving = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-event-' AND label BEGINSWITH 'Thanksgiving,'"))
        XCTAssertEqual(thanksgiving.count, 1)
        let eventID = thanksgiving.firstMatch.identifier
        XCTAssertTrue(otherGroup.exists)
        app.buttons["calendar-day-close"].tap()
        XCTAssertTrue(split.isSelected)
        XCTAssertEqual(picker.value as? String, "All children")

        chooseCalendarChild("Julio", in: app)
        XCTAssertFalse(split.label.localizedCaseInsensitiveContains("split night"), split.label)
        XCTAssertFalse(app.descendants(matching: .any)["custody-key-split"].firstMatch.exists)
        split.tap()
        XCTAssertTrue(stayHeading("Alexis", children: ["Julio"], in: app).exists)
        XCTAssertEqual(eventRow("Thanksgiving", in: app).identifier, eventID)
        app.buttons["calendar-day-close"].tap()
        capture("Calendar header Julio", in: app)
        next.tap()
        XCTAssertTrue(app.staticTexts["December 2026"].exists)
        capture("Calendar header next month", in: app)
        app.buttons["Previous month"].tap()

        let selected = app.buttons["calendar-day-2026-11-25"]
        selected.tap()
        XCTAssertTrue(app.staticTexts["calendar-stay-dates"].exists)
        app.buttons["calendar-day-close"].tap()
        XCTAssertTrue(selected.isSelected)
        XCTAssertEqual(app.buttons["calendar-child-picker"].value as? String, "Julio")
        capture("Calendar header returning from stay", in: app)

        app.tabBars.buttons["Meals"].tap()
        app.tabBars.buttons["Calendar"].tap()
        XCTAssertTrue(title.isHittable)
        capture("Calendar header returning from tab", in: app)
        app.openFamilySettings()
        app.buttons["Appearance"].tap()
        app.buttons["Dark"].tap()
        app.tabBars.buttons["Calendar"].tap()
        picker.tap()
        app.buttons["All children"].tap()
        XCTAssertEqual(picker.value as? String, "All children")
        XCTAssertTrue(app.buttons["Calendar options"].isHittable)
        XCTAssertTrue(app.buttons["Add event"].isHittable)
        capture("Calendar header dark", in: app)
        split.tap()
        XCTAssertTrue(ownGroup.waitForExistence(timeout: 5))
        XCTAssertTrue(otherGroup.isHittable)
        let eventRows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-event-'"))
        XCTAssertEqual(eventRows.element(boundBy: 0).label, "Thanksgiving, All day · All children, Edit event")
        XCTAssertTrue(app.buttons["calendar-day-add-event"].isHittable)
        capture("Combined split night Day details in dark", in: app)
        app.buttons["calendar-day-close"].tap()
        let visibleDate = app.buttons["calendar-day-2026-11-01"]
        XCTAssertTrue(visibleDate.isHittable)
        visibleDate.tap()
        XCTAssertEqual(app.staticTexts["calendar-day-title"].label, "Sunday, November 1, 2026")
        XCTAssertEqual(app.buttons.matching(identifier: "calendar-day-close").count, 1)
    }

    func testCalendarTitleAndMonthControlsAtAccessibilityTextSize() {
        let app = launch(november: true, largeText: true, siblingStay: "split-night")
        XCTAssertTrue(app.buttons["Next month"].waitForExistence(timeout: 8))
        let title = app.staticTexts["Calendar"].firstMatch
        XCTAssertTrue(title.isHittable)
        XCTAssertLessThanOrEqual(title.frame.maxX, app.frame.maxX)
        XCTAssertTrue(app.buttons["Calendar options"].isHittable)
        XCTAssertTrue(app.buttons["Add event"].isHittable)
        XCTAssertTrue(app.buttons["calendar-child-picker"].isHittable)
        XCTAssertEqual(app.buttons["calendar-child-picker"].value as? String, "All children")
        capture("Calendar header accessibility text", in: app)
        app.buttons["Next month"].tap()
        XCTAssertTrue(app.staticTexts["December 2026"].exists)
    }

    func testDayDetailsOpensTheSelectedDateAndNavigatesToStayOrEvent() throws {
        let app = launch(november: true)
        chooseCalendarChild("Everett", in: app)
        app.openFamilySettings()
        app.buttons["Appearance"].tap()
        app.buttons["Dark"].tap()
        app.tabBars.buttons["Calendar"].tap()
        let fourth = app.buttons["calendar-day-2026-11-04"]
        let tenth = app.buttons["calendar-day-2026-11-10"]
        let header = app.staticTexts["calendar-day-title"]
        let close = app.buttons["calendar-day-close"]
        let addEvent = app.buttons["calendar-day-add-event"]
        XCTAssertTrue(fourth.waitForExistence(timeout: 8))
        fourth.tap()
        XCTAssertTrue(header.waitForExistence(timeout: 5))
        XCTAssertTrue(header.label.contains("Wednesday, November 4"), header.label)
        XCTAssertTrue(stayHeading("Dad", children: ["Everett"], in: app).exists)
        XCTAssertTrue(app.staticTexts["No events scheduled"].exists)
        XCTAssertTrue(addEvent.isHittable)
        XCTAssertFalse(app.buttons["Finish schedule setup"].exists)
        capture("November 4 Day details in dark mode", in: app)
        close.tap()
        XCTAssertTrue(fourth.isSelected)

        let third = app.buttons["calendar-day-2026-11-03"]
        XCTAssertTrue(third.isHittable)
        third.tap()
        XCTAssertTrue(header.label.contains("Tuesday, November 3"), header.label)
        XCTAssertTrue(stayHeading("Mom", children: ["Everett"], in: app).exists)
        close.tap()
        XCTAssertTrue(third.isSelected)
        tenth.tap()
        XCTAssertTrue(header.label.contains("Tuesday, November 10"), header.label)
        XCTAssertEqual(app.buttons.matching(identifier: "calendar-day-close").count, 1)
        let conference = eventRow("School conference", in: app)
        XCTAssertTrue(conference.waitForExistence(timeout: 4))
        XCTAssertFalse(app.staticTexts["No events scheduled"].exists)
        let dayHeaderY = header.frame.minY
        conference.tap()
        XCTAssertTrue(app.navigationBars["Edit event"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.textFields["Event title"].value as? String, "School conference")
        let options = app.buttons["More options"]
        let save = app.buttons["calendar-event-save"]
        XCTAssertTrue(options.isHittable && save.isHittable)
        // The native footer exposes its padding and bottom safe area in the button's
        // accessibility frame. Measure where the colored primary control actually starts.
        let saveFill = try pixelBounds(in: save) { r, g, b in max(r, g, b) - min(r, g, b) > 40 }
        let gap = save.frame.minY + saveFill.minY - options.frame.maxY
        XCTAssertGreaterThanOrEqual(gap, 10)
        XCTAssertLessThanOrEqual(gap, 20)
        app.buttons["calendar-event-back"].tap()
        XCTAssertTrue(header.label.contains("Tuesday, November 10"), header.label)
        XCTAssertEqual(header.frame.minY, dayHeaderY, accuracy: 2)
        XCTAssertTrue(app.staticTexts["calendar-stay-dates"].exists)
        XCTAssertFalse(app.navigationBars["Stay details"].exists)
        XCTAssertTrue(header.label.contains("Tuesday, November 10"), header.label)
        close.tap()
        XCTAssertFalse(header.exists)
        XCTAssertTrue(tenth.isSelected)
        XCTAssertFalse(third.isSelected)
        XCTAssertFalse(fourth.isSelected)
        XCTAssertTrue(app.staticTexts["November 2026"].exists)
        XCTAssertEqual(app.buttons["calendar-child-picker"].value as? String, "Everett")
    }

    func testMiddleNightOpensSharedStayAndCarriesChildrenIntoSwap() {
        let app = launch(november: true, siblingStay: "shared", calendarNow: "2026-11-29T18:00:00Z")
        app.openFamilySettings()
        app.buttons["Appearance"].tap()
        app.buttons["Dark"].tap()
        app.tabBars.buttons["Calendar"].tap()
        let selected = app.buttons["calendar-day-2026-11-07"]
        let dayTitle = app.staticTexts["calendar-day-title"]
        let stayRow = stayHeading("Dad", children: ["Everett", "Avery"], in: app)
        selected.tap()
        XCTAssertTrue(dayTitle.label.contains("Saturday, November 7"), dayTitle.label)
        XCTAssertTrue(stayRow.waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["calendar-pickup"].firstMatch.exists)
        app.openWeeklyHandoffFromDay(on: "2026-11-04")
        let bar = app.navigationBars["Stay details"]
        XCTAssertTrue(bar.waitForExistence(timeout: 4))
        let stayCalendar = app.scrollViews["calendar-stay-content"]
        let fourth = stayCalendar.buttons["week-date-2026-11-04"]
        XCTAssertTrue(fourth.isSelected)
        XCTAssertTrue((fourth.value as? String)?.contains("Dad") == true)
        stayCalendar.buttons["week-next"].tap()
        let eleventh = stayCalendar.buttons["week-date-2026-11-11"]
        XCTAssertTrue(eleventh.waitForExistence(timeout: 5))
        XCTAssertTrue((eleventh.value as? String)?.contains("Dad") == true)
        stayCalendar.buttons["week-previous"].tap()
        let children = app.descendants(matching: .any)["calendar-stay-child"].firstMatch
        XCTAssertEqual(children.label, "8 nights with Dad")
        XCTAssertEqual(children.value as? String, "For Everett and Avery")
        for (end, expected) in [("04", ["Driver not set", "Wed", "Nov 4", "8:00", "AM", "Mom’s home"]),
                                ("12", ["Driver not set", "Thu", "Nov 12", "8:00", "AM", "Dad’s home"])] {
            let matches = app.descendants(matching: .any).matching(identifier: "stay-pickup-2026-11-" + end)
            XCTAssertEqual(matches.count, 1)
            let announcement = matches.firstMatch.label
            for value in expected { XCTAssertTrue(announcement.contains(value), announcement) }
        }
        let adjust = app.buttons["calendar-stay-adjust"]
        XCTAssertTrue(adjust.isHittable)
        capture("November 7 shared Stay details in dark mode", in: app)
        app.buttons["calendar-stay-back"].tap()
        XCTAssertTrue(dayTitle.waitForExistence(timeout: 4))
        XCTAssertTrue(dayTitle.label.contains("Wednesday, November 4"), dayTitle.label)
        app.openWeeklyHandoffFromDay(on: "2026-11-04")
        adjust.tap()
        let swap = app.navigationBars["Adjust schedule"]
        XCTAssertTrue(swap.waitForExistence(timeout: 5))
        let requestChildren = app.buttons["swap-children"]
        XCTAssertEqual(requestChildren.value as? String, "Everett, Avery")
        requestChildren.tap()
        checkChild("Everett", selected: true, in: app)
        checkChild("Avery", selected: true, in: app)
        checkChild("Riley", selected: false, in: app)
        app.buttons["Avery"].tap()
        submitPicker(in: app)
        XCTAssertEqual(requestChildren.value as? String, "Everett")
        app.buttons["swap-back"].tap()
        XCTAssertTrue(bar.waitForExistence(timeout: 4))
        XCTAssertEqual(children.value as? String, "For Everett and Avery")
        app.buttons["calendar-stay-close"].tap()
        app.buttons["calendar-mode-month"].tap()
        XCTAssertFalse(dayTitle.exists)
        XCTAssertTrue(selected.isSelected)
        XCTAssertTrue(app.staticTexts["November 2026"].exists)
        XCTAssertEqual(app.buttons["calendar-child-picker"].value as? String, "All children")

        chooseCalendarChild("Everett", in: app)
        selected.tap()
        app.buttons["calendar-day-close"].tap()
        let options = app.buttons["Calendar options"]
        options.tap()
        app.buttons["Add Nov 7 to Calendar"].tap()
        let systemEditor = app.navigationBars["New Event"]
        XCTAssertTrue(systemEditor.waitForExistence(timeout: 5))
        XCTAssertEqual(app.textViews["title-field"].value as? String, "Everett with Dad")
        systemEditor.buttons["cancel-button"].tap()
        XCTAssertTrue(selected.isSelected)
        options.tap()
        app.buttons["Request overnight change"].tap()
        let change = app.navigationBars["Change request"]
        XCTAssertTrue(change.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["swap-children"].exists)
        change.buttons["Cancel"].tap()
        XCTAssertTrue(selected.isSelected)
        XCTAssertEqual(app.buttons["calendar-child-picker"].value as? String, "Everett")

        // The Week agenda exposes the transfer on each boundary.
        for (number, recipient, location) in [("04", "Dad", "Mom’s home"), ("12", "Mom", "Dad’s home")] {
            let key = "2026-11-" + number
            app.buttons["calendar-day-" + key].tap()
            let labels = app.weekHandoffLabelsRestoringDay(on: key)
            let terms = ["8:00", location, "Everett", recipient + " picks up"]
            XCTAssertTrue(labels.contains { label in terms.allSatisfy(label.contains) }, labels.description)
            app.buttons["calendar-day-close"].tap()
        }
        app.buttons["calendar-day-2026-11-30"].tap()
        let dates = app.descendants(matching: .any)["calendar-stay-dates"].firstMatch
        XCTAssertTrue(dates.waitForExistence(timeout: 5))
        XCTAssertEqual(dates.label, "5 nights with Mom, Sunday, November 29 through Thursday, December 3, 2026")
        XCTAssertEqual(children.value as? String, "For Everett")
    }

    private func openNovemberSwap(on day: String = "2026-11-13", in app: XCUIApplication) {
        let date = app.buttons["calendar-day-" + day]
        bringIntoView(date, in: app)
        date.tap()
        dayAdjust(app, children: ["Everett", "Avery"]).tap()
        XCTAssertTrue(app.navigationBars["Adjust schedule"].waitForExistence(timeout: 5))
    }

    private func pickerNight(_ key: String, in app: XCUIApplication) -> XCUIElement {
        let grid = app.scrollViews["swap-month-content"]
        let night = grid.buttons["swap-night-" + key]
        for _ in 0..<18 {
            if night.exists { break }
            let first = grid.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'swap-night-20'")).firstMatch
            guard first.exists else { break }
            let arrow = grid.buttons[key < String(first.identifier.suffix(10)) ? "Previous month" : "Next month"]
            bringIntoView(arrow, in: app)
            arrow.tap()
        }
        return night
    }

    private func selectSwapNights(_ dates: [String], side: String, in app: XCUIApplication) {
        app.buttons[side].tap()
        for date in dates {
            let night = pickerNight(date, in: app)
            guard night.exists else { XCTFail("Unable to reach " + date); return }
            XCTAssertTrue(night.isEnabled, night.label)
            bringIntoView(night, in: app)
            night.tap()
            XCTAssertTrue(night.isSelected, night.label)
        }
        app.buttons["swap-selection-back"].tap()
        XCTAssertTrue(app.navigationBars["Adjust schedule"].waitForExistence(timeout: 4))
    }

    private func checkNovemberRequestCaregivers(in app: XCUIApplication) {
        XCTAssertTrue(app.navigationBars["Swap request"].waitForExistence(timeout: 5))
        let details = app.buttons["swap-review-disclosure"]
        let approve = app.buttons["schedule-request-approve"]
        let footer = approve.exists ? approve : app.buttons["schedule-request-withdraw"]
        let scroll = app.scrollViews["swap-review-scroll"]
        for _ in 0..<4 {
            if details.isHittable && details.frame.maxY < footer.frame.minY { break }
            let from = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
            let to = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.22))
            from.press(forDuration: 0.05, thenDragTo: to)
        }
        XCTAssertLessThan(details.frame.maxY, footer.frame.minY)
        details.tap()
        let rows = app.descendants(matching: .any)
        XCTAssertTrue(rows["swap-review-2026-11-12"].firstMatch.waitForExistence(timeout: 4))
        XCTAssertTrue(rows["swap-review-2026-11-12"].firstMatch.label.contains("Current plan: Alexis. Proposed: Patrick"))
        XCTAssertTrue(rows["swap-review-2026-11-19"].firstMatch.label.contains("Current plan: Patrick. Proposed: Alexis"))
    }

    private func approvePersistedSwapAsAlexis(in app: XCUIApplication) {
        app.terminate()
        app.launchEnvironment["TW_TEST_SWAP_RECIPIENT"] = "1"
        app.launchCalendar()
        chooseCalendarChild("Everett", in: app)
        app.buttons["calendar-day-2026-11-12"].tap()
        let pending = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-pending-'"))
        XCTAssertEqual(pending.count, 1)
        pending.firstMatch.tap()
        checkNovemberRequestCaregivers(in: app)
        let approve = app.buttons["schedule-request-approve"]
        bringIntoView(approve, in: app)
        approve.tap()
        XCTAssertTrue(app.staticTexts["calendar-day-title"].waitForExistence(timeout: 5))
        XCTAssertFalse(pending.firstMatch.exists)
        app.buttons["calendar-day-close"].tap()
    }

    private func selectPicturedCoverNights(in app: XCUIApplication) {
        openNovemberSwap(on: "2026-11-23", in: app)
        XCTAssertEqual(app.buttons["swap-giving"].label, "Nights for Mom")
        XCTAssertEqual(app.buttons["swap-taking"].label, "Nights for Dad")
        app.buttons["swap-giving"].tap()
        XCTAssertTrue(app.staticTexts["Nights for Mom"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["swap-picker-children"].label, "For Everett and Avery")
        XCTAssertEqual(app.staticTexts["swap-month-title"].label, "November 2026")
        let forward = app.buttons["swap-picker-done"]
        XCTAssertEqual(forward.label, "Choose return nights")
        XCTAssertFalse(forward.isEnabled)
        XCTAssertFalse(app.buttons["swap-selected-more"].exists)
        for number in 23...29 {
            let night = app.buttons["swap-night-2026-11-" + String(number)]
            XCTAssertTrue(night.label.contains("November \(number)") && night.label.contains("2026"), night.label)
            let unavailable = (25...26).contains(number)
            XCTAssertTrue(night.label.localizedCaseInsensitiveContains(unavailable ? "Mom" : "Dad"), night.label)
            XCTAssertEqual((night.value as? String)?.hasPrefix("Unavailable"), unavailable)
            XCTAssertTrue(controlText(night).localizedCaseInsensitiveContains(unavailable ? "unavailable" : "available"))
            if [23, 24, 27].contains(number) {
                night.tap()
                XCTAssertTrue(night.isSelected)
                XCTAssertTrue(app.buttons["swap-chip-2026-11-" + String(number)].exists)
            }
        }
        app.buttons["swap-night-2026-11-25"].tap()
        XCTAssertTrue(app.staticTexts["swap-month-inspection-reason"].label.contains("Mom"))
        XCTAssertEqual(app.staticTexts["swap-selected-count"].label, "3 cover nights selected")
        XCTAssertTrue(forward.isHittable && forward.isEnabled)
    }

    private func selectPicturedReturnNights(in app: XCUIApplication) {
        selectPicturedCoverNights(in: app)
        app.buttons["swap-picker-done"].tap()
        XCTAssertTrue(app.staticTexts["Nights for Dad"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["swap-selection-back"].label, "Back to Cover nights")
        XCTAssertEqual(app.staticTexts["swap-picker-children"].label, "For Everett and Avery")
        XCTAssertEqual(app.staticTexts["swap-selected-count"].label, "0 return nights selected")
        XCTAssertFalse(app.buttons["swap-selected-more"].exists)
        XCTAssertFalse(app.buttons["swap-picker-done"].isEnabled)

        app.buttons["swap-night-2026-11-30"].tap()
        app.scrollViews["swap-month-content"].buttons["Next month"].tap()
        app.buttons["swap-night-2026-12-01"].tap()
        app.buttons["swap-night-2026-12-16"].tap()
        XCTAssertTrue(app.staticTexts["swap-month-inspection-reason"].label.contains("Dad"))
        app.buttons["swap-night-2026-12-18"].tap()
        for number in 14...20 {
            let night = app.buttons["swap-night-2026-12-" + String(number)]
            let unavailable = (16...17).contains(number)
            XCTAssertTrue(night.label.contains("December \(number)") && night.label.contains("2026"), night.label)
            XCTAssertTrue(night.label.localizedCaseInsensitiveContains(unavailable ? "Dad" : "Mom"), night.label)
            XCTAssertEqual((night.value as? String)?.hasPrefix("Unavailable"), unavailable)
            XCTAssertEqual(night.isSelected, number == 18)
        }
        let count = app.staticTexts["swap-selected-count"]
        let summary = app.staticTexts["swap-cover-count"]
        let forward = app.buttons["swap-picker-done"]
        XCTAssertEqual(count.label, "3 return nights selected")
        XCTAssertFalse(app.buttons["swap-selected-more"].exists)
        XCTAssertEqual(summary.label, "Mom would cover 3 nights.")
        for date in ["2026-11-30", "2026-12-01", "2026-12-18"] {
            let chip = app.buttons["swap-chip-" + date]
            XCTAssertTrue(chip.isHittable, date)
            XCTAssertLessThan(count.frame.midY, chip.frame.midY)
            XCTAssertLessThan(chip.frame.midY, summary.frame.midY)
        }
        XCTAssertLessThan(summary.frame.midY, forward.frame.midY)
        XCTAssertEqual(forward.label, "Review swap")
        XCTAssertTrue(forward.isEnabled && forward.isHittable)
    }

    private func expandSwapReview(in app: XCUIApplication) -> XCUIElementQuery {
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'swap-review-20'"))
        XCTAssertFalse(rows.firstMatch.exists)
        let disclosure = app.buttons["swap-review-disclosure"]
        bringIntoView(disclosure, in: app)
        disclosure.tap()
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(disclosure.label, "Hide all \(rows.count) nights")
        return rows
    }

    @MainActor
    func testPatrickChoosesNightsForAlexisInDarkMode() throws {
        try verifySwapComposer(initiatedByAlexis: false)
    }

    @MainActor
    func testAlexisChoosesNightsForPatrickInLightMode() throws {
        try verifySwapComposer(initiatedByAlexis: true)
    }

    @MainActor
    private func verifySwapComposer(initiatedByAlexis: Bool) throws {
        continueAfterFailure = false
        let app = launch(november: true, siblingStay: "pending-swaps")
        if initiatedByAlexis {
            app.terminate()
            app.launchEnvironment["TW_TEST_SWAP_RECIPIENT"] = "1"
            app.launchCalendar()
        } else {
            app.openFamilySettings()
            app.buttons["Appearance"].tap()
            app.buttons["Dark"].tap()
            app.tabBars.buttons["Calendar"].tap()
        }
        app.buttons["calendar-day-2026-11-25"].tap()
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-adjust-'")).firstMatch.tap()
        let sender = initiatedByAlexis ? "Alexis" : "Patrick"
        let recipient = initiatedByAlexis ? "Patrick" : "Alexis"
        let offer = app.buttons["swap-giving"]
        let request = app.buttons["swap-taking"]
        let send = app.buttons["swap-primary"]
        XCTAssertTrue(offer.waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["swap-children"].value as? String, "All children")
        XCTAssertTrue(app.staticTexts["Nights to swap"].exists)
        XCTAssertEqual(offer.label, "Nights for " + recipient)
        XCTAssertEqual(request.label, "Nights for " + sender)
        XCTAssertLessThan(offer.frame.midY, request.frame.midY)
        XCTAssertTrue(app.staticTexts["The schedule changes when " + recipient + " accepts."].isHittable)

        func verifyRow(_ row: XCUIElement, summary: String) throws {
            XCTAssertEqual(row.value as? String, summary)
            let visible = try renderedLabel(row)
            XCTAssertTrue(visible.contains(row.label), visible)
            XCTAssertFalse(visible.localizedCaseInsensitiveContains("Choose"), visible)
            XCTAssertFalse(visible.localizedCaseInsensitiveContains("Edit"), visible)
        }
        try verifyRow(offer, summary: "No nights selected")
        try verifyRow(request, summary: "No nights selected")
        XCTAssertEqual(send.label, "Send request to " + recipient)
        XCTAssertFalse(send.isEnabled)
        capture(initiatedByAlexis ? "Alexis composer in light mode" : "swap-composer-empty", in: app)

        if #available(iOS 27, *), !initiatedByAlexis {
            let voiceOver = XCUIDevice.shared.voiceOverService
            let wasEnabled = voiceOver.isEnabled
            do {
                defer { if !wasEnabled { try? voiceOver.disable() } }
                if !wasEnabled { try voiceOver.enable() }
                offer.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap()
                let spokenOffer = try voiceOver.currentSpeech().utterance
                let spokenRequest = try voiceOver.moveForward().utterance
                for (row, speech) in [(offer, spokenOffer), (request, spokenRequest)] {
                    XCTAssertTrue(speech.localizedCaseInsensitiveContains(row.label), speech)
                    XCTAssertTrue(speech.localizedCaseInsensitiveContains("No nights selected"), speech)
                }
            }
        }
        let offered = initiatedByAlexis ? ["27", "28"] : ["25", "26"]
        let requested = initiatedByAlexis ? "25" : "27"
        func night(_ number: String) -> XCUIElement { app.buttons["swap-night-2026-11-" + number] }
        let back = app.buttons["swap-selection-back"]
        func openRow(_ row: XCUIElement, current: String, horizontalOffset: CGFloat) {
            let title = row.label
            row.coordinate(withNormalizedOffset: CGVector(dx: horizontalOffset, dy: 0.5)).tap()
            XCTAssertEqual(app.staticTexts["swap-picker-title"].label, title)
            XCTAssertTrue(app.staticTexts["Select from " + current + "’s nights."].exists)
        }
        openRow(offer, current: sender, horizontalOffset: 0.07)
        XCTAssertTrue((night(requested).value as? String)?.hasPrefix("Unavailable") == true)
        for number in offered {
            XCTAssertEqual(night(number).value as? String, "Available")
            XCTAssertTrue(night(number).label.contains("Overnight with " + sender))
            night(number).tap()
        }
        back.tap()
        let offerRange = "Nov " + offered[0] + "–" + offered[1]
        try verifyRow(offer, summary: offerRange)
        try verifyRow(request, summary: "No nights selected")
        XCTAssertEqual(send.label, "Send request to " + recipient)
        XCTAssertFalse(send.isEnabled)
        if !initiatedByAlexis { capture("swap-composer-offer-selected", in: app) }
        openRow(request, current: recipient, horizontalOffset: 0.95)
        XCTAssertTrue((night(offered[0]).value as? String)?.hasPrefix("Unavailable") == true)
        XCTAssertEqual(night(requested).value as? String, "Available")
        XCTAssertTrue(night(requested).label.contains("Overnight with " + recipient))
        night(requested).tap()
        back.tap()
        try verifyRow(offer, summary: offerRange)
        try verifyRow(request, summary: "Nov " + requested)
        XCTAssertTrue(send.isEnabled)
        XCTAssertEqual(send.label, "Review swap")
        if !initiatedByAlexis { capture("swap-composer-both-selected", in: app) }

        openRow(offer, current: sender, horizontalOffset: 0.95)
        for number in offered {
            XCTAssertTrue(night(number).isSelected)
            night(number).tap()
        }
        back.tap()
        try verifyRow(offer, summary: "No nights selected")
        XCTAssertFalse(send.isEnabled)
        openRow(request, current: recipient, horizontalOffset: 0.07)
        XCTAssertTrue(night(requested).isSelected)
        night(requested).tap()
        back.tap()
        try verifyRow(request, summary: "No nights selected")
    }

    func testNovemberFamilySendsSwapAndWithdrawsFromItsReceipt() {
        continueAfterFailure = false
        let app = launch(november: true, siblingStay: "pending-swaps")
        app.openFamilySettings()
        app.buttons["Appearance"].tap()
        app.buttons["Dark"].tap()
        app.buttons["Accent color"].tap()
        app.buttons["Blue"].tap()
        app.tabBars.buttons["Calendar"].tap()
        app.buttons["calendar-day-2026-11-25"].tap()
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-adjust-'")).firstMatch.tap()
        app.buttons["swap-giving"].tap()
        for key in ["2026-11-25", "2026-11-26"] { app.buttons["swap-night-" + key].tap() }
        app.buttons["swap-picker-done"].tap()
        for key in ["2026-11-27", "2026-11-28"] { app.buttons["swap-night-" + key].tap() }
        app.buttons["swap-picker-done"].tap()
        XCTAssertEqual(app.staticTexts["swap-review-headline"].label, "2 nights for 2 nights")
        app.buttons["swap-review-send"].doubleTap()
        verifySentSwap(to: "Alexis", in: app)
        app.openHomeTab()
        let pending = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'home-request-'"))
        bringIntoView(pending.firstMatch, in: app)
        XCTAssertEqual(pending.count, 1)
        let id = String(pending.firstMatch.identifier.dropFirst("home-request-".count))
        XCTAssertTrue(pending.firstMatch.label.contains("Waiting for Alexis"))
        pending.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Swap request"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["schedule-request-status"].label, "Waiting for Alexis")
        XCTAssertTrue(app.staticTexts["schedule-request-sender"].label.hasPrefix("Sent by Patrick · "))
        XCTAssertEqual(app.staticTexts["schedule-request-children"].label, "For Everett, Elijah, Jordon & Julio")
        let details = app.buttons["swap-review-details"]
        XCTAssertEqual(details.label, "Night-by-night changes")
        capture("Pending swap receipt", in: app)
        details.tap()
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'swap-review-night-'"))
        XCTAssertEqual(rows.allElementsBoundByIndex.map(\.identifier),
                       ["2026-11-25", "2026-11-26", "2026-11-27", "2026-11-28"].map { "swap-review-night-" + $0 })
        app.buttons["schedule-request-withdraw"].tap()
        app.buttons["Keep request"].tap()
        XCTAssertEqual(app.staticTexts["schedule-request-status"].label, "Waiting for Alexis")
        app.buttons["schedule-request-withdraw"].tap()
        app.alerts.buttons["Withdraw request"].tap()
        let withdrawn = app.staticTexts["request-withdrawn-confirmation"]
        XCTAssertTrue(withdrawn.waitForExistence(timeout: 5))
        XCTAssertEqual(withdrawn.label, "Swap request withdrawn")
        XCTAssertFalse(app.navigationBars["Swap request"].exists)
        XCTAssertEqual(pending.count, 0)
        app.tabBars.buttons["Calendar"].tap()
        XCTAssertTrue(app.buttons["calendar-day-2026-11-25"].label.contains("Patrick"))
        app.openHomeRequestList()
        let history = app.buttons["schedule-request-" + id]
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        XCTAssertTrue(history.label.contains("Withdrawn"))
    }

    func testCreatePickupAlongsidePendingSwapAndAcceptWithoutReassigningNight() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment = ["TW_TEST_RUN": UUID().uuidString, "TW_TEST_SKIP_SETUP": "1",
                                 "TW_TEST_JOINED_FAMILY": "1", "TW_TEST_CALENDAR_NOVEMBER": "1",
                                 "TW_TEST_SIBLING_STAY": "pending-swaps", "TW_TEST_PENDING_SWAP": "1"]
        app.launchCalendar()
        chooseCalendarChild("Everett", in: app)
        app.scrollViews["swap-month-content"].buttons["Next month"].tap()
        let night = app.buttons["calendar-day-2026-12-12"]
        let agreedNight = night.label
        night.tap()
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-adjust-'")).firstMatch.tap()
        app.segmentedControls["swap-request-type"].buttons["Pickup/drop-off"].tap()
        XCTAssertTrue(app.navigationBars["Pickup change"].waitForExistence(timeout: 4))
        app.textFields["Location (optional)"].tap()
        app.textFields["Location (optional)"].typeText("School office")
        app.buttons["pickup-request-send"].tap()
        XCTAssertTrue(app.staticTexts["Waiting for Alexis"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "School office", "School office")).firstMatch.exists)
        app.buttons["schedule-request-close"].tap()
        let calendar = app.buttons["calendar-child-picker"].value as? String
        XCTAssertTrue(calendar?.contains("Everett") == true)
        app.openHomeTab()
        let requests = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'home-request-'"))
        XCTAssertEqual(requests.count, 2)
        app.terminate()
        app.launchEnvironment["TW_TEST_SWAP_RECIPIENT"] = "1"
        app.launchCalendar()
        app.openHomeTab()
        let pickup = requests.matching(NSPredicate(format: "label CONTAINS 'Pickup change'")).firstMatch
        bringIntoView(pickup, in: app)
        pickup.tap()
        app.buttons["schedule-request-approve"].tap()
        XCTAssertTrue(app.staticTexts["Accepted"].waitForExistence(timeout: 5))
        app.buttons["schedule-request-close"].tap()
        XCTAssertEqual(requests.count, 1)
        app.tabBars.buttons["Calendar"].tap()
        chooseCalendarChild("Everett", in: app)
        if !night.exists { app.scrollViews["swap-month-content"].buttons["Next month"].tap() }
        let owner = agreedNight.contains("Patrick") ? "Patrick" : "Alexis"
        XCTAssertTrue(night.label.contains(owner))
        night.tap()
        let pickupRow = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'School office'"))
        XCTAssertTrue(pickupRow.firstMatch.exists)
    }

    private func openSwapReview(cover: [String], returns: [String], fixture: String = "swap-tiles",
                                initiatedByAlexis: Bool = false) -> XCUIApplication {
        let recipient = initiatedByAlexis ? "Patrick" : "Alexis"
        let app = launch(november: true, siblingStay: fixture, asCoParent: initiatedByAlexis)
        app.openFamilySettings()
        app.buttons["Appearance"].tap()
        app.buttons["Dark"].tap()
        app.buttons["Accent color"].tap()
        app.buttons["Blue"].tap()
        app.tabBars.buttons["Calendar"].tap()
        app.buttons["calendar-day-2026-11-25"].tap()
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-adjust-'")).firstMatch.tap()
        XCTAssertEqual(app.buttons["swap-children"].value as? String, "All children")
        app.buttons["swap-giving"].tap()

        for dates in [cover, returns] {
            for key in dates {
                let night = pickerNight(key, in: app)
                XCTAssertTrue(night.isEnabled, key)
                if !night.isHittable { bringIntoView(night, in: app) }
                night.tap()
                XCTAssertTrue(night.isSelected, key)
            }
            app.buttons["swap-picker-done"].tap()
        }
        XCTAssertTrue(app.navigationBars["Review swap"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["swap-review-children"].label, "For Everett, Elijah, Jordon, and Julio")
        XCTAssertEqual(app.staticTexts["swap-review-acceptance"].label, "The schedule changes when " + recipient + " accepts.")
        XCTAssertEqual(app.buttons["swap-review-send"].label, "Send request to " + recipient)
        XCTAssertTrue(app.buttons["swap-review-send"].isEnabled)
        return app
    }

    func testSubmittedSmallExchangeMatchesBothParentsAndDraft() {
        verifySubmittedExchange("Small", patrickNights: [14], alexisNights: [16])
    }

    func testSubmittedFebruaryTwoForTwoExchangeMatchesBothParentsAndDraft() {
        verifySubmittedExchange("February two-for-two", patrickNights: [9, 10], alexisNights: [16, 17])
    }

    func testSubmittedFebruaryTwoForTwoInitiatedByAlexis() {
        verifySubmittedExchange("February two-for-two by Alexis", patrickNights: [9, 10],
                                alexisNights: [16, 17], initiatedByAlexis: true)
    }

    func testSubmittedLeapDayExchangeMatchesBothParentsAndDraft() {
        verifySubmittedExchange("Leap Day", patrickNights: [20, 23, 24, 25, 28, 29], alexisNights: [16, 17, 18])
    }

    func testSubmittedLargeExchangeMatchesDraftOverflowForBothParents() {
        verifySubmittedExchange("Large", patrickNights: [14, 15, 20, 23, 24, 25, 28, 29], alexisNights: [16, 17, 18])
    }

    func testSubmittedCrossMonthExchangeKeepsTheWrappedDraftRows() {
        verifySubmittedExchange("Cross Month", patrickNights: [14, 15, 20, 23, 24, 28], alexisNights: [16, 17, 18],
                                patrickMarchNights: [4])
    }

    private func verifySubmittedExchange(_ example: String, patrickNights: [Int], alexisNights: [Int],
                                         patrickMarchNights: [Int] = [], initiatedByAlexis: Bool = false) {
        continueAfterFailure = false
        let family = UUID()
        let app = XCUIApplication()
        app.launchEnvironment = ["TW_TEST_RUN": family.uuidString, "TW_TEST_SKIP_SETUP": "1",
                                 "TW_TEST_JOINED_FAMILY": "1", "TW_TEST_SIBLING_STAY": "weekly-agenda",
                                 "TW_TEST_WEEK_CASE": "day-details", "TW_TEST_CALENDAR_NOW": "2028-02-01T18:00:00Z"]
        if initiatedByAlexis { app.launchEnvironment["TW_TEST_SWAP_RECIPIENT"] = "1" }
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.large.rawValue]
        for suffix: UInt8 in [1, 3] {
            var bytes = family.uuid
            bytes.15 ^= suffix
            let key = "-appearance." + UUID(uuid: bytes).uuidString.lowercased()
            app.launchArguments += [key + ".mode", "Dark", key + ".dark", "ember"]
        }
        app.launchCalendar()
        let origin = app.buttons["calendar-day-2028-02-01"]
        XCTAssertTrue(origin.waitForExistence(timeout: 8))
        for (caregiver, nights) in [("Patrick", patrickNights), ("Alexis", alexisNights)] {
            for night in nights {
                let cell = app.buttons[String(format: "calendar-day-2028-02-%02d", night)]
                XCTAssertTrue(cell.label.contains(caregiver), cell.label)
            }
        }
        origin.tap()
        dayAdjust(app).tap()
        app.buttons["swap-giving"].tap()
        let patrick = patrickNights.map { String(format: "2028-02-%02d", $0) }
            + patrickMarchNights.map { String(format: "2028-03-%02d", $0) }
        let alexis = alexisNights.map { String(format: "2028-02-%02d", $0) }
        let given = initiatedByAlexis ? alexis : patrick
        let returned = initiatedByAlexis ? patrick : alexis
        for keys in [given, returned] {
            for key in keys {
                let cell = pickerNight(key, in: app)
                bringIntoView(cell, in: app)
                cell.tap()
                XCTAssertTrue(cell.isSelected, key)
            }
            app.buttons["swap-picker-done"].tap()
        }
        XCTAssertTrue(app.navigationBars["Review swap"].waitForExistence(timeout: 5))
        let expectsOverflow = given.count > 7
        XCTAssertEqual(app.buttons["swap-review-more-cover"].exists, expectsOverflow)
        let detailsTitle = expectsOverflow ? "View all \(given.count + returned.count) nights" : "See night-by-night changes"
        XCTAssertEqual(app.buttons["swap-review-disclosure"].label, detailsTitle)
        let monthNames = app.scrollViews["swap-review-scroll"].staticTexts
        if patrickMarchNights.isEmpty {
            XCTAssertEqual(monthNames.matching(identifier: "February").count, expectsOverflow ? 0 : 2)
        } else {
            XCTAssertGreaterThanOrEqual(monthNames.matching(identifier: "February").count, 2)
            XCTAssertEqual(monthNames.matching(identifier: "March").count, 1)
            let all = app.descendants(matching: .any)
            let february = all["swap-review-range-" + given[0]].firstMatch
            let march = all["swap-review-range-2028-03-04"].firstMatch
            XCTAssertGreaterThan(march.frame.minY - february.frame.minY, 30)
        }
        compareSubmittedReview(example, cover: given, returns: returned, in: app,
                               sender: initiatedByAlexis ? "Alexis" : "Patrick",
                               recipient: initiatedByAlexis ? "Patrick" : "Alexis")
    }

    private func verifySwapReviewChanges(cover: [String], returns: [String], in app: XCUIApplication) {
        let dates = (cover + returns).sorted()
        let rows = expandSwapReview(in: app)
        verifySwapReviewRows(rows, dates: dates, cover: cover)
    }

    private func verifySwapReviewRows(_ rows: XCUIElementQuery, dates: [String], cover: [String]) {
        XCTAssertEqual(rows.allElementsBoundByIndex.map(\.identifier), dates.map { "swap-review-" + $0 })
        for date in dates {
            let label = rows["swap-review-" + date].label.lowercased()
            let plans = label.components(separatedBy: "proposed")
            let isCover = cover.contains(date)
            XCTAssertEqual(plans.count, 2, label)
            XCTAssertTrue(plans.first?.contains(isCover ? "patrick" : "alexis") == true, label)
            XCTAssertTrue(plans.last?.contains(isCover ? "alexis" : "patrick") == true, label)
        }
    }

    func testUnequalSwapCalendarAlignmentForEachSender() throws {
        try verifyUnequalSwapCalendarAlignment(patrick: ["2026-11-27"])
    }

    func testTwoForThreeSwapCalendarAlignmentForEachSender() throws {
        try verifyUnequalSwapCalendarAlignment(patrick: ["2026-11-27", "2026-11-28"])
    }

    private func verifyUnequalSwapCalendarAlignment(patrick: [String]) throws {
        continueAfterFailure = false
        let single = patrick.count == 1
        let offerCount = single ? "1 night" : "2 nights"
        let number = single ? "one" : "two"
        let alexis = ["2026-11-25", "2026-11-26", "2026-11-29"]
        for initiatedByAlexis in [false, true] {
            let app = openSwapReview(cover: initiatedByAlexis ? alexis : patrick, returns: initiatedByAlexis ? patrick : alexis,
                                     fixture: "avatar-stay", initiatedByAlexis: initiatedByAlexis)
            let exchange = initiatedByAlexis ? "three for " + number : number + " for three"
            capture("Aligned swap - " + exchange, in: app)
            let all = app.descendants(matching: .any)
            XCTAssertEqual(app.staticTexts["swap-review-headline"].label, initiatedByAlexis ? "3 nights for " + offerCount : offerCount + " for 3 nights")
            let offerName = all["swap-review-transfer-cover"].firstMatch
            let returnName = all["swap-review-transfer-return"].firstMatch
            XCTAssertEqual(offerName.label, initiatedByAlexis ? "Patrick gets 3 nights" : "Alexis gets " + offerCount)
            XCTAssertEqual(returnName.label, initiatedByAlexis ? "Alexis gets " + offerCount : "Patrick gets 3 nights")
            XCTAssertEqual(app.buttons["swap-review-disclosure"].label, "See night-by-night changes")
            let months = app.staticTexts.matching(NSPredicate(format: "label == 'November'")).allElementsBoundByIndex
                .sorted { $0.frame.minY < $1.frame.minY }
            XCTAssertEqual(months.count, 2)
            XCTAssertEqual(months[0].frame.minX, returnName.frame.minX, accuracy: 0.5)
            XCTAssertEqual(months[1].frame.minX, offerName.frame.minX, accuracy: 0.5)
            XCTAssertEqual(months[0].frame.minX, months[1].frame.minX, accuracy: 0.5)

            func band(starting date: String, blue: Bool, weekdays: [String]) throws -> CGRect {
                let row = all["swap-review-range-" + date].firstMatch
                for weekday in weekdays { XCTAssertTrue(row.label.contains(weekday), row.label) }
                let fill = try pixelBounds(in: row) { red, green, b in
                    blue ? (b > green + 15 && green > red + 15) : (green > red + 15 && green > b + 15)
                }
                return fill.offsetBy(dx: row.frame.minX, dy: row.frame.minY)
            }
            let offeredBand = try band(starting: patrick[0], blue: false, weekdays: single ? ["Fri"] : ["Fri", "Sat"])
            let wednesdayThursday = try band(starting: alexis[0], blue: true, weekdays: ["Wed", "Thu"])
            let sunday = try band(starting: alexis[2], blue: true, weekdays: ["Sun"])
            XCTAssertEqual(offeredBand.minX, (initiatedByAlexis ? returnName : offerName).frame.minX, accuracy: 0.5)
            XCTAssertEqual(wednesdayThursday.minX, (initiatedByAlexis ? offerName : returnName).frame.minX, accuracy: 0.5)
            let offeredColumnWidth = offeredBand.width / CGFloat(patrick.count)
            XCTAssertEqual(offeredBand.minX + offeredColumnWidth / 2, wednesdayThursday.minX + wednesdayThursday.width / 4, accuracy: 0.5)
            XCTAssertEqual(offeredColumnWidth, sunday.width, accuracy: 0.5)
            XCTAssertEqual(offeredBand.height, sunday.height, accuracy: 0.5)
            XCTAssertEqual(wednesdayThursday.width, sunday.width * 2, accuracy: 0.5)
            XCTAssertLessThan(wednesdayThursday.maxX, sunday.minX)
            // The band itself announces the full date. A separate printed date line would repeat it.
            XCTAssertFalse(app.staticTexts[single ? "Fri, Nov 27" : "Nov 27–28"].exists)
            compareSubmittedReview(exchange, cover: initiatedByAlexis ? alexis : patrick,
                                   returns: initiatedByAlexis ? patrick : alexis, in: app,
                                   sender: initiatedByAlexis ? "Alexis" : "Patrick",
                                   recipient: initiatedByAlexis ? "Patrick" : "Alexis")
            app.terminate()
        }
    }

    func testReviewSingleNightEachNamesTheReceivingCaregivers() throws {
        continueAfterFailure = false
        let cover = ["2026-11-25"]
        let returns = ["2026-11-27"]
        let app = openSwapReview(cover: cover, returns: returns)
        capture("Swap review - one night each", in: app)
        let all = app.descendants(matching: .any)
        XCTAssertEqual(app.staticTexts["swap-review-headline"].label, "1 night for 1 night")
        let months = app.staticTexts.matching(NSPredicate(format: "label == 'November'")).allElementsBoundByIndex
            .sorted { $0.frame.minY < $1.frame.minY }
        XCTAssertEqual(months.count, 2)
        var widths: [CGFloat] = []
        for (index, date) in (returns + cover).enumerated() {
            let name = all[index == 0 ? "swap-review-transfer-return" : "swap-review-transfer-cover"].firstMatch
            let fullDate = index == 0 ? "Fri, Nov 27" : "Wed, Nov 25"
            let band = all["swap-review-range-" + date].firstMatch
            XCTAssertEqual(name.label, index == 0 ? "Patrick gets 1 night" : "Alexis gets 1 night")
            XCTAssertTrue(band.label.contains(fullDate))
            XCTAssertFalse(app.staticTexts[fullDate].exists)
            XCTAssertEqual(months[index].frame.minX, name.frame.minX, accuracy: 0.5)
            let fill = try pixelBounds(in: band) { red, green, blue in
                index == 0 ? (blue > green + 15 && green > red + 15) : (green > red + 15 && green > blue + 15)
            }
            XCTAssertEqual(band.frame.minX + fill.minX, name.frame.minX, accuracy: 0.5)
            widths.append(fill.width)
        }
        XCTAssertEqual(widths[0], widths[1], accuracy: 0.5)
        let disclosure = app.buttons["swap-review-disclosure"]
        XCTAssertEqual(disclosure.label, "See night-by-night changes")
        verifySwapReviewChanges(cover: cover, returns: returns, in: app)
        disclosure.tap()
        XCTAssertEqual(disclosure.label, "See night-by-night changes")
        compareSubmittedReview("one for one", cover: cover, returns: returns, in: app)
    }

    private func verifyBreakdownAvatars(wednesday: XCUIElement, friday: XCUIElement) throws {
        var currentLeading: [CGFloat] = []
        var proposedLeading: [CGFloat] = []
        for (row, alexisIsCurrent) in [(wednesday, true), (friday, false)] {
            let blue = try pixelBounds(in: row) { red, green, blue in blue > green + 15 && green > red + 15 }
            let green = try pixelBounds(in: row) { red, green, blue in green > red + 15 && green > blue + 15 }
            let current = alexisIsCurrent ? green : blue
            let proposed = alexisIsCurrent ? blue : green
            XCTAssertLessThan(current.maxX, proposed.minX)
            XCTAssertEqual(current.midY, proposed.midY, accuracy: 1)
            for (avatar, end) in [(current, proposed.minX), (proposed, row.frame.width)] {
                XCTAssertEqual(avatar.width, 24, accuracy: 1)
                XCTAssertEqual(avatar.height, 24, accuracy: 1)
                let name = try pixelBounds(in: row, horizontalRange: avatar.maxX..<end) { min($0, $1, $2) > 220 }
                // Glyph side bearings add up to two points to the layout gap.
                XCTAssertEqual(name.minX - avatar.maxX, 8, accuracy: 2)
            }
            currentLeading.append(row.frame.minX + current.minX)
            proposedLeading.append(row.frame.minX + proposed.minX)
        }
        XCTAssertEqual(currentLeading[0], currentLeading[1], accuracy: 0.5)
        XCTAssertEqual(proposedLeading[0], proposedLeading[1], accuracy: 0.5)
    }

    func testTwoForEightSummaryOpensTheSameTenNightListFromEitherControl() throws {
        continueAfterFailure = false
        let cover = ["2026-11-27", "2026-11-28"]
        let returns = ["2026-11-25", "2026-11-26", "2026-11-29", "2026-12-04",
                       "2026-12-05", "2026-12-09", "2026-12-10", "2026-12-13"]
        let app = openSwapReview(cover: cover, returns: returns, fixture: "avatar-stay")
        let all = app.descendants(matching: .any)
        let more = app.buttons["swap-review-more-return"]
        let main = app.buttons["swap-review-disclosure"]
        let rows = all.matching(NSPredicate(format: "identifier BEGINSWITH 'swap-review-20'"))
        let summaryRows = all.matching(NSPredicate(format: "identifier BEGINSWITH 'swap-review-range-'"))
        let dates = (cover + returns).sorted()
        capture("Swap review - two for eight", in: app)
        XCTAssertEqual(app.staticTexts["swap-review-headline"].label, "2 nights for 8 nights")
        XCTAssertEqual(all["swap-review-transfer-cover"].firstMatch.label, "Alexis gets 2 nights")
        XCTAssertEqual(all["swap-review-transfer-return"].firstMatch.label, "Patrick gets 8 nights")
        XCTAssertEqual(summaryRows.count, 3)
        for (key, range, count) in [(cover[0], "Nov 27–28", "2 nights"),
                                    (returns[0], "Nov 25–26", "2 nights"), (returns[2], "Nov 29", "1 night")] {
            let row = summaryRows["swap-review-range-" + key]
            XCTAssertTrue(row.label.contains(range), row.label)
            XCTAssertTrue(row.label.contains(count), row.label)
        }
        XCTAssertFalse(app.buttons["swap-review-more-cover"].exists)
        let scroll = app.scrollViews["swap-review-scroll"]
        let firstNight = rows["swap-review-" + dates[0]]
        // The system scroll view extends behind the sheet's navigation bar.
        let visibleTop = max(scroll.frame.minY, app.navigationBars["Review swap"].frame.maxY)
        func verifyBreakdownIsAtTop() {
            XCTAssertEqual(main.label, "Hide all 10 nights")
            XCTAssertEqual(main.frame.minY, visibleTop, accuracy: 2)
            XCTAssertTrue(firstNight.isHittable)
            XCTAssertGreaterThanOrEqual(firstNight.frame.minY, main.frame.maxY)
            XCTAssertLessThanOrEqual(firstNight.frame.maxY, scroll.frame.maxY + 1)
        }
        for (entry, trigger) in [more, main].enumerated() {
            XCTAssertFalse(rows.firstMatch.exists)
            XCTAssertEqual(main.label, "View all 10 nights")
            XCTAssertEqual(more.label, "5 more nights for Patrick. Show all 10 nights.")
            XCTAssertGreaterThanOrEqual(more.frame.height, 44)
            XCTAssertGreaterThanOrEqual(more.frame.width, 44)
            bringIntoView(trigger, in: app)
            trigger.tap()
            XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
            verifySwapReviewRows(rows, dates: dates, cover: cover)
            verifyBreakdownIsAtTop()
            if entry == 0 {
                capture("Swap review - caregiver breakdown", in: app)
                try verifyBreakdownAvatars(wednesday: firstNight, friday: rows["swap-review-2026-11-27"])
            }

            scroll.swipeDown()
            XCTAssertGreaterThanOrEqual(more.frame.minY, visibleTop)
            XCTAssertTrue(more.isHittable)
            XCTAssertTrue(more.isEnabled)
            XCTAssertEqual(more.value as? String, "Expanded")
            XCTAssertGreaterThan(main.frame.minY, visibleTop + 20)
            more.tap()
            verifyBreakdownIsAtTop()
            XCTAssertEqual(rows.allElementsBoundByIndex.map(\.identifier), dates.map { "swap-review-" + $0 })
            main.tap()
            XCTAssertFalse(rows.firstMatch.exists)
            XCTAssertTrue(more.isHittable)
            XCTAssertEqual(more.value as? String, "Collapsed")
            XCTAssertEqual(main.label, "View all 10 nights")
        }
        compareSubmittedReview("two for eight", cover: cover, returns: returns, in: app)
    }

    func testReviewSwapGroupsFiveNightsEachAndRecalculatesAfterEditing() throws {
        continueAfterFailure = false
        let cover = ["2026-11-25", "2026-11-26", "2026-12-04", "2026-12-05", "2026-12-06"]
        let returns = ["2026-11-27", "2026-11-28", "2026-11-29", "2026-12-02", "2026-12-03"]
        let app = openSwapReview(cover: cover, returns: returns)
        capture("Swap review - five nights each", in: app)
        let headline = app.staticTexts["swap-review-headline"]
        XCTAssertEqual(headline.label, "5 nights for 5 nights")
        let all = app.descendants(matching: .any)
        XCTAssertEqual(all["swap-review-transfer-cover"].firstMatch.label, "Alexis gets 5 nights")
        XCTAssertEqual(all["swap-review-transfer-return"].firstMatch.label, "Patrick gets 5 nights")
        for (first, weekdays) in [("2026-11-25", ["Wed", "Thu"]), ("2026-12-04", ["Fri", "Sat", "Sun"]),
                                  ("2026-11-27", ["Fri", "Sat", "Sun"]), ("2026-12-02", ["Wed", "Thu"])] {
            let row = all["swap-review-range-" + first].firstMatch
            for weekday in weekdays { XCTAssertTrue(row.label.contains(weekday), row.label) }
            let isPatrick = returns.contains(first)
            let band = try pixelBounds(in: row) { red, green, blue in
                isPatrick ? (blue > green + 15 && green > red + 15) : (green > red + 15 && green > blue + 15)
            }
            XCTAssertGreaterThan(band.width, band.height * 2, row.label)
        }
        let disclosure = app.buttons["swap-review-disclosure"]
        XCTAssertEqual(disclosure.label, "See night-by-night changes")
        verifySwapReviewChanges(cover: cover, returns: returns, in: app)
        capture("Review swap – ten chronological nights", in: app)
        let back = app.buttons["swap-selection-back"]
        XCTAssertEqual(back.label, "Back to Return nights")
        back.tap()
        XCTAssertEqual(app.staticTexts["swap-month-title"].label, "December 2026")
        let thursday = app.buttons["swap-night-2026-12-03"]
        XCTAssertTrue(thursday.isSelected)
        thursday.tap()
        app.buttons["swap-picker-done"].tap()
        XCTAssertEqual(headline.label, "5 nights for 4 nights")
        XCTAssertEqual(disclosure.label, "See night-by-night changes")
        let wednesday = all["swap-review-range-2026-12-02"].firstMatch.label
        XCTAssertTrue(wednesday.contains("Wed") && !wednesday.contains("Thu"), wednesday)
        let editedReturns = returns.filter { $0 != "2026-12-03" }
        verifySwapReviewChanges(cover: cover, returns: editedReturns, in: app)
        compareSubmittedReview("five for four after editing", cover: cover, returns: editedReturns, in: app)

        // Sending the initial selection needs its own family because the edited request reserves nights.
        let original = openSwapReview(cover: cover, returns: returns)
        compareSubmittedReview("five for five", cover: cover, returns: returns, in: original)
    }

    func testReviewLongStayAndPartialRangeSummaryExposeEveryNight() {
        continueAfterFailure = false
        let cover = (25...30).map { "2026-11-" + String($0) } + (1...6).map { "2026-12-0" + String($0) }
        let returns = ([9, 10, 11, 16, 17, 18] + Array(21...26)).map { String(format: "2026-12-%02d", $0) }
        let app = openSwapReview(cover: cover, returns: returns, fixture: "swap-long-stay")
        capture("Swap review - twelve nights each", in: app)
        let all = app.descendants(matching: .any)
        XCTAssertEqual(app.staticTexts["swap-review-headline"].label, "12 nights for 12 nights")
        XCTAssertEqual(all["swap-review-transfer-cover"].firstMatch.label, "Alexis gets 12 nights")
        XCTAssertEqual(all["swap-review-transfer-return"].firstMatch.label, "Patrick gets 12 nights")
        for (first, range, count) in [("2026-11-25", "Nov 25–Dec 6", "12 nights"),
                                      ("2026-12-09", "Dec 9–11", "3 nights"), ("2026-12-16", "Dec 16–18", "3 nights")] {
            let row = all["swap-review-range-" + first].firstMatch
            let text = (row.label + (row.value as? String ?? "")).filter { !$0.isWhitespace }
            XCTAssertTrue(text.contains(range.filter { !$0.isWhitespace }) && text.contains(count.filter { !$0.isWhitespace }), text)
        }
        XCTAssertEqual(app.buttons["swap-review-more-return"].label, "6 more nights for Patrick. Show all 24 nights.")
        XCTAssertEqual(app.buttons["swap-review-disclosure"].label, "View all 24 nights")
        verifySwapReviewChanges(cover: cover, returns: returns, in: app)
        compareSubmittedReview("twelve for twelve", cover: cover, returns: returns, in: app)
    }

    func testReturnMonthInLightModeReviewsTheSixDatesWithoutSending() {
        let app = launch(november: true, siblingStay: "swap-week")
        selectPicturedReturnNights(in: app)
        capture("Return month – December in light mode", in: app)
        app.buttons["swap-picker-done"].tap()
        XCTAssertTrue(app.navigationBars["Review swap"].waitForExistence(timeout: 5))
        let rows = expandSwapReview(in: app)
        let dates = ["2026-11-23", "2026-11-24", "2026-11-27", "2026-11-30", "2026-12-01", "2026-12-18"]
        XCTAssertEqual(rows.allElementsBoundByIndex.map(\.identifier), dates.map { "swap-review-" + $0 })
        XCTAssertEqual(app.buttons["swap-review-send"].label, "Send request to Mom")
        let back = app.buttons["swap-selection-back"]
        XCTAssertEqual(back.label, "Back to Return nights")
        back.tap()
        XCTAssertTrue(app.buttons["swap-night-2026-12-18"].isSelected)
        XCTAssertEqual(back.label, "Back to Cover nights")
        back.tap()
        XCTAssertTrue(app.buttons["swap-night-2026-11-27"].isSelected)
        back.tap()
        XCTAssertEqual(app.buttons["swap-giving"].value as? String, "Nov 23 + 2 more")
        XCTAssertEqual(app.buttons["swap-taking"].value as? String, "Nov 30 + 2 more")
        app.buttons["swap-back"].tap()
        XCTAssertTrue(app.navigationBars["Stay details"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-stay-pending-'")).firstMatch.exists)
    }

    func testCoverSummaryTracksMonthAndOffscreenChipAcrossYearBoundary() {
        let app = launch(november: true, siblingStay: "swap-tiles")
        app.buttons["calendar-day-2026-11-25"].tap()
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-adjust-'")).firstMatch.tap()
        app.buttons["swap-giving"].tap()
        let count = app.staticTexts["swap-selected-count"]
        let breakdown = app.staticTexts["swap-month-breakdown"]
        let november = ["2026-11-25", "2026-11-26", "2026-11-30"]
        let december = ["2026-12-01", "2026-12-04", "2026-12-05", "2026-12-06"]
        for key in november + december { pickerNight(key, in: app).tap() }
        XCTAssertEqual(count.label, "7 cover nights selected")
        XCTAssertEqual(breakdown.label, "4 this month · 3 in other months")
        XCTAssertTrue(app.buttons["swap-selected-more"].exists)
        let january = pickerNight("2027-01-01", in: app)
        XCTAssertEqual(app.staticTexts["swap-month-title"].label, "January 2027")
        XCTAssertEqual(breakdown.label, "0 this month · 7 in other months")
        let januaryNights = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'swap-night-2027-01' AND value == 'Available'"))
        XCTAssertTrue(january.exists && januaryNights.firstMatch.exists)
        let januaryKey = String(januaryNights.firstMatch.identifier.suffix(10))
        januaryNights.firstMatch.tap()
        XCTAssertEqual(breakdown.label, "1 this month · 7 in other months")
        let offscreen = app.buttons["swap-chip-2026-11-25"]
        bringIntoView(offscreen, in: app)
        offscreen.tap()
        XCTAssertEqual(count.label, "7 cover nights selected")
        XCTAssertFalse(pickerNight(november[0], in: app).isSelected)
        XCTAssertEqual(breakdown.label, "2 this month · 5 in other months")
        app.buttons["swap-picker-done"].tap()
        for key in ["2026-11-27", "2026-11-28", "2026-11-29"] { pickerNight(key, in: app).tap() }
        XCTAssertEqual(app.staticTexts["swap-cover-count"].label, "Alexis would cover 7 nights.")
        app.buttons["swap-picker-done"].tap()
        XCTAssertEqual(app.staticTexts["swap-review-headline"].label, "7 nights for 3 nights")
        let rows = expandSwapReview(in: app)
        XCTAssertEqual(rows.allElementsBoundByIndex.last?.identifier, "swap-review-" + januaryKey)
        compareSubmittedReview("year boundary seven for three", cover: Array(november.dropFirst()) + december + [januaryKey],
                               returns: ["2026-11-27", "2026-11-28", "2026-11-29"], in: app)
    }

    private func openNovemberReturnPicker(appearance: String) -> XCUIApplication {
        let app = launch(november: true, siblingStay: "swap-tiles")
        app.openFamilySettings()
        app.buttons["Appearance"].tap()
        app.buttons[appearance].tap()
        app.buttons["Accent color"].tap()
        app.buttons["Blue"].tap()
        app.tabBars.buttons["Calendar"].tap()
        app.buttons["calendar-day-2026-11-25"].tap()
        dayAdjust(app).tap()
        XCTAssertEqual(app.buttons["swap-children"].value as? String, "All children")
        app.buttons["swap-giving"].tap()
        for key in ["2026-11-25", "2026-11-26"] {
            app.buttons["swap-night-" + key].tap()
        }
        app.scrollViews["swap-month-content"].buttons["Next month"].tap()
        app.buttons["swap-night-2026-12-01"].tap()
        app.buttons["swap-picker-done"].tap()
        for number in 27...29 {
            let night = app.buttons["swap-night-2026-11-" + String(number)]
            XCTAssertTrue(night.isEnabled)
            night.tap()
        }
        app.scrollViews["swap-month-content"].buttons["Next month"].tap()
        for date in ["2026-12-02", "2026-12-03"] {
            let night = app.buttons["swap-night-" + date]
            XCTAssertTrue(night.isEnabled)
            night.tap()
        }
        app.scrollViews["swap-month-content"].buttons["Previous month"].tap()
        return app
    }

    private func addTwoCoverNights(in app: XCUIApplication) {
        for date in ["2026-11-30", "2026-12-04"] {
            let night = pickerNight(date, in: app)
            XCTAssertTrue(night.isEnabled && !night.isSelected, night.label)
            night.tap()
        }
    }

    private func openSelectedReturnTiles(appearance: String) -> XCUIApplication {
        let app = openNovemberReturnPicker(appearance: appearance)
        app.buttons["swap-selected-more"].tap()
        XCTAssertEqual(app.staticTexts["swap-selected-title"].label, "Patrick’s return nights")
        XCTAssertEqual(app.staticTexts["swap-selected-children"].label, "Everett, Elijah, Jordon, and Julio")
        XCTAssertEqual(app.staticTexts["swap-selected-count-summary"].label, "5 nights selected")
        let editorTop = app.buttons["swap-selected-cancel"].frame.minY
        print("Compact return editor header \(editorTop) screen \(app.frame.height)")
        XCTAssertGreaterThan(editorTop, app.frame.midY)
        return app
    }

    /// Measure the visible picker itself before any gesture can scroll or expand its sheet.
    private func monthPickerBounds(_ context: String, in app: XCUIApplication) -> ClosedRange<CGFloat> {
        let header = app.buttons["swap-selection-back"]
        let forward = app.buttons["swap-picker-done"]
        XCTAssertTrue(header.isHittable && forward.isHittable, context)
        let top = header.frame.minY
        let bottom = forward.frame.maxY
        print("Month picker \(context) header \(top) footer \(bottom) screen \(app.frame.height)")
        capture(context, in: app)
        XCTAssertGreaterThan(bottom - top, app.frame.height * 0.5, context)
        return top...max(top, bottom)
    }

    private func assertPickerRestored(_ context: String, to expected: ClosedRange<CGFloat>, in app: XCUIApplication) {
        let header = app.buttons["swap-selection-back"]
        let forward = app.buttons["swap-picker-done"]
        let finished = NSPredicate { _, _ in
            abs(header.frame.minY - expected.lowerBound) <= 2 &&
                abs(forward.frame.maxY - expected.upperBound) <= 2 &&
                header.isHittable && forward.isHittable
        }
        let restoration = XCTNSPredicateExpectation(predicate: finished, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [restoration], timeout: 5), .completed, context)
        let bounds = monthPickerBounds(context, in: app)
        XCTAssertEqual(bounds.lowerBound, expected.lowerBound, accuracy: 2, context)
        XCTAssertEqual(bounds.upperBound, expected.upperBound, accuracy: 2, context)
    }

    func testSwapComposerRestoresHeightAfterChoosingNightsFromDay() {
        verifySwapComposerHeight(throughWeek: false)
    }

    func testSwapComposerRestoresHeightAfterChoosingNightsFromWeeklyDay() {
        verifySwapComposerHeight(throughWeek: true)
    }

    private func verifySwapComposerHeight(throughWeek: Bool) {
        continueAfterFailure = false
        let app = launch(november: true, siblingStay: "swap-tiles")
        if throughWeek { chooseCalendarChild("Everett", in: app) }
        app.buttons["calendar-day-2026-11-25"].tap()
        if throughWeek {
            app.buttons["calendar-day-close"].tap()
            app.buttons["calendar-mode-week"].tap()
            app.buttons["week-heading-2026-11-25"].tap()
            app.dayAdjustment(for: "Everett").tap()
        } else {
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-adjust-'")).firstMatch.tap()
        }
        let back = app.buttons["swap-back"]
        let pickerBack = app.buttons["swap-selection-back"]
        let children = app.buttons["swap-children"]
        let primary = app.buttons["swap-primary"]
        let cover = app.buttons["swap-giving"]
        let returns = app.buttons["swap-taking"]
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        let compactY = back.frame.minY
        XCTAssertEqual(back.label, "Back to Day")
        XCTAssertEqual(cover.value as? String, "No nights selected")
        XCTAssertEqual(returns.value as? String, "No nights selected")

        func roundTrip(_ row: XCUIElement, date: String? = nil, expectedY: CGFloat) {
            row.tap()
            XCTAssertTrue(pickerBack.waitForExistence(timeout: 5))
            let pickerY = pickerBack.frame.minY
            if expectedY == compactY {
                XCTAssertLessThan(pickerY, compactY - 20, "The month grid should have more room than the composer.")
            }
            if let date {
                let night = app.buttons["swap-night-" + date]
                XCTAssertTrue(night.isEnabled)
                night.tap()
                XCTAssertTrue(night.isSelected)
            }
            pickerBack.tap()
            XCTAssertTrue(back.waitForExistence(timeout: 5))
            let landedY = back.frame.minY
            print("Swap sheet from \(throughWeek ? "Weekly Day" : "Monthly Day"), \(row.identifier), \(date ?? "no change"): composer y=\(expectedY), picker y=\(pickerY), Back y=\(landedY)")
            XCTAssertEqual(landedY, expectedY, accuracy: 2)
            XCTAssertEqual(children.value as? String, throughWeek ? "Everett" : "All children")
            XCTAssertTrue(app.segmentedControls["swap-request-type"].buttons["Swap days"].isSelected)
        }

        roundTrip(cover, expectedY: compactY)
        roundTrip(returns, expectedY: compactY)
        roundTrip(cover, date: "2026-11-25", expectedY: compactY)
        XCTAssertTrue(controlText(cover).contains("Nov 25"))
        roundTrip(returns, date: "2026-11-27", expectedY: compactY)
        XCTAssertTrue(controlText(cover).contains("Nov 25"))
        XCTAssertTrue(controlText(returns).contains("Nov 27"))
        XCTAssertTrue(primary.isEnabled)

        let screen = app.coordinate(withNormalizedOffset: .zero)
        let grabber = screen.withOffset(CGVector(dx: app.frame.midX, dy: compactY - 12))
        let top = screen.withOffset(CGVector(dx: app.frame.midX, dy: app.frame.minY + 80))
        grabber.press(forDuration: 0.1, thenDragTo: top, withVelocity: .fast, thenHoldForDuration: 0.1)
        let expandedY = back.frame.minY
        XCTAssertLessThan(expandedY, compactY - 30)
        roundTrip(cover, date: "2026-11-26", expectedY: expandedY)
        roundTrip(returns, date: "2026-11-28", expectedY: expandedY)
        XCTAssertEqual(cover.value as? String, "Nov 25–26")
        XCTAssertEqual(returns.value as? String, "Nov 27–28")
        XCTAssertEqual(primary.label, "Review swap")
        XCTAssertTrue(primary.isEnabled)
    }

    func testSelectedNightEditsRestoreMonthPickerOnBothSides() {
        let app = openNovemberReturnPicker(appearance: "Dark")
        let more = app.buttons["swap-selected-more"]
        let done = app.buttons["swap-selected-done"]
        let cancel = app.buttons["swap-selected-cancel"]
        let count = app.staticTexts["swap-selected-count"]
        let december = ["2026-12-02", "2026-12-03"]
        let november = ["2026-11-27", "2026-11-28", "2026-11-29"]
        let chips = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'swap-chip-'"))
        let returns = monthPickerBounds("Five return nights", in: app)
        let row = app.buttons["swap-night-2026-11-27"]
        let rowY = row.frame.minY
        XCTAssertEqual(count.label, "5 return nights selected")
        let visible = chips.allElementsBoundByIndex
        XCTAssertEqual(visible.map(\.identifier), (november + december).prefix(visible.count).map { "swap-chip-" + $0 })
        XCTAssertEqual(more.label, "+\(5 - visible.count) more")
        XCTAssertTrue(visible.allSatisfy { abs($0.frame.midY - more.frame.midY) < 2 })
        if app.frame.width >= 393 {
            XCTAssertEqual(visible.count, 3)
            XCTAssertEqual(more.label, "+2 more")
        }

        more.tap()
        done.tap()
        assertPickerRestored("return unchanged Done", to: returns, in: app)
        more.tap()
        for date in december { app.buttons["swap-selected-night-" + date].tap() }
        cancel.tap()
        assertPickerRestored("return changed Cancel", to: returns, in: app)
        XCTAssertEqual(row.frame.minY, rowY, accuracy: 2)
        XCTAssertEqual(count.label, "5 return nights selected")

        more.tap()
        for date in november + december { XCTAssertTrue(app.buttons["swap-selected-night-" + date].isSelected) }
        for date in december { app.buttons["swap-selected-night-" + date].tap() }
        XCTAssertEqual(app.staticTexts["swap-selected-count-summary"].label, "3 nights selected")
        done.tap()
        assertPickerRestored("return after removing December dates", to: returns, in: app)
        XCTAssertEqual(row.frame.minY, rowY, accuracy: 2)
        XCTAssertEqual(app.staticTexts["swap-month-title"].label, "November 2026")
        XCTAssertEqual(count.label, "3 return nights selected")
        XCTAssertEqual(chips.allElementsBoundByIndex.map(\.identifier), november.map { "swap-chip-" + $0 })
        XCTAssertFalse(more.exists)
        for date in november { XCTAssertTrue(app.buttons["swap-night-" + date].isSelected) }
        app.buttons["swap-chip-2026-11-28"].tap()
        XCTAssertFalse(app.buttons["swap-night-2026-11-28"].isSelected)
        XCTAssertEqual(count.label, "2 return nights selected")
        XCTAssertEqual(app.staticTexts["swap-cover-count"].label, "Alexis would cover 3 nights.")
        app.scrollViews["swap-month-content"].buttons["Next month"].tap()
        for date in december { XCTAssertFalse(app.buttons["swap-night-" + date].isSelected) }

        app.buttons["swap-selection-back"].tap()
        addTwoCoverNights(in: app)
        let cover = monthPickerBounds("Five cover nights", in: app)
        let first = app.buttons["swap-night-2026-12-01"]
        let coverRowY = first.frame.minY
        more.tap()
        XCTAssertEqual(app.staticTexts["swap-selected-title"].label, "Nights Alexis would cover")
        app.buttons["swap-selected-night-2026-11-30"].tap()
        cancel.tap()
        assertPickerRestored("cover changed Cancel", to: cover, in: app)
        XCTAssertEqual(first.frame.minY, coverRowY, accuracy: 2)
        more.tap()
        for date in ["2026-11-30", "2026-12-04"] {
            let tile = app.buttons["swap-selected-night-" + date]
            XCTAssertTrue(tile.isSelected)
            tile.tap()
        }
        done.tap()
        assertPickerRestored("cover changed Done", to: cover, in: app)
        XCTAssertEqual(first.frame.minY, coverRowY, accuracy: 2)
        XCTAssertEqual(app.staticTexts["swap-month-title"].label, "December 2026")
        XCTAssertTrue(first.isSelected)
        XCTAssertFalse(app.buttons["swap-night-2026-12-04"].isSelected)
        XCTAssertEqual(count.label, "3 cover nights selected")
        XCTAssertFalse(more.exists)
        app.buttons["swap-selection-back"].tap()
        XCTAssertEqual(app.buttons["swap-giving"].value as? String, "Nov 25 + 2 more")
        XCTAssertEqual(app.buttons["swap-taking"].value as? String, "Nov 27 + 1 more")
    }

    func testReturnNightEditsRestorePickerOpenedDirectlyFromComposer() {
        let app = openNovemberReturnPicker(appearance: "Light")
        let back = app.buttons["swap-selection-back"]
        back.tap()
        back.tap()
        app.buttons["swap-taking"].tap()
        XCTAssertEqual(back.label, "Back to Swap days")
        let initial = monthPickerBounds("direct return before edit", in: app)
        let edit = app.buttons["swap-selected-more"]
        let done = app.buttons["swap-selected-done"]
        edit.tap()
        done.tap()
        assertPickerRestored("direct return unchanged Done", to: initial, in: app)
        edit.tap()
        app.buttons["swap-selected-night-2026-11-28"].tap()
        done.tap()
        assertPickerRestored("direct return changed Done", to: initial, in: app)
        XCTAssertEqual(app.staticTexts["swap-month-title"].label, "November 2026")
        XCTAssertEqual(app.staticTexts["swap-selected-count"].label, "4 return nights selected")
        XCTAssertTrue(app.buttons["swap-night-2026-11-27"].isSelected)
        XCTAssertFalse(app.buttons["swap-night-2026-11-28"].isSelected)
        XCTAssertTrue(app.buttons["swap-night-2026-11-29"].isSelected)
        XCTAssertEqual(app.staticTexts["swap-cover-count"].label, "Alexis would cover 3 nights.")
    }

    private func uncheckSaturdayAndCapture(_ name: String, in app: XCUIApplication) {
        let tiles = (27...29).map { app.buttons["swap-selected-night-2026-11-" + String($0)] }
        let initialFrames = tiles.map(\.frame)
        XCTAssertTrue(tiles.allSatisfy { $0.isHittable && $0.isSelected })
        XCTAssertEqual(initialFrames[0].midY, initialFrames[2].midY, accuracy: 2)
        XCTAssertLessThan(initialFrames[0].maxX, initialFrames[1].minX)
        XCTAssertLessThan(initialFrames[1].maxX, initialFrames[2].minX)
        tiles[1].tap()
        XCTAssertEqual(tiles.map(\.isSelected), [true, false, true])
        XCTAssertEqual(tiles.map(\.frame), initialFrames)
        XCTAssertTrue(tiles[1].label.contains("Saturday, November 28, 2026"))
        XCTAssertEqual(app.staticTexts["swap-selected-count-summary"].label, "4 nights selected")
        XCTAssertTrue(app.staticTexts["November 2026"].exists)
        capture(name, in: app)
    }

    func testSelectedReturnTilesApplyRestoreAndClearInDarkMode() {
        let app = openSelectedReturnTiles(appearance: "Dark")
        uncheckSaturdayAndCapture("Compact return nights in dark mode", in: app)
        let saturdayTile = app.buttons["swap-selected-night-2026-11-28"]
        let count = app.staticTexts["swap-selected-count-summary"]
        saturdayTile.tap()
        XCTAssertTrue(saturdayTile.isSelected)
        XCTAssertEqual(count.label, "5 nights selected")
        saturdayTile.tap()
        let done = app.buttons["swap-selected-done"]
        done.tap()
        let nights = (27...29).map { app.buttons["swap-night-2026-11-" + String($0)] }
        XCTAssertEqual(nights.map(\.isSelected), [true, false, true])
        XCTAssertTrue(nights[1].isEnabled)
        XCTAssertEqual(app.staticTexts["swap-month-title"].label, "November 2026")
        XCTAssertEqual(app.staticTexts["swap-cover-count"].label, "Alexis would cover 3 nights.")
        let back = app.buttons["swap-selection-back"]
        let compactTop = back.frame.minY
        let screen = app.coordinate(withNormalizedOffset: .zero)
        let handle = screen.withOffset(CGVector(dx: app.frame.midX, dy: compactTop - 8))
        handle.press(forDuration: 0.08, thenDragTo: screen.withOffset(CGVector(dx: app.frame.midX, dy: 20)))
        let expandedTop = back.frame.minY
        if compactTop > 110 { XCTAssertLessThan(expandedTop, compactTop - 20) }
        nights[1].tap()
        app.buttons["swap-selected-more"].tap()
        XCTAssertEqual(count.label, "5 nights selected")
        let keys = ["2026-11-27", "2026-11-28", "2026-11-29", "2026-12-02", "2026-12-03"]
        for key in keys.dropLast() { app.buttons["swap-selected-night-" + key].tap() }
        XCTAssertEqual(count.label, "1 night selected")
        app.buttons["swap-selected-night-2026-12-03"].tap()
        XCTAssertEqual(count.label, "0 nights selected")
        XCTAssertTrue(done.isEnabled)
        done.tap()
        XCTAssertTrue(nights.allSatisfy { !$0.isSelected && $0.isEnabled })
        XCTAssertEqual(back.frame.minY, expandedTop, accuracy: 2)
        XCTAssertFalse(app.buttons["swap-selected-more"].exists)
        XCTAssertFalse(app.buttons["swap-picker-done"].isEnabled)
        XCTAssertEqual(app.staticTexts["swap-cover-count"].label, "Alexis would cover 3 nights.")
    }

    func testSelectedReturnTilesCancelAndSwipeThenEditCoverAcrossMonths() {
        let app = openSelectedReturnTiles(appearance: "Light")
        uncheckSaturdayAndCapture("Compact return nights in light mode", in: app)
        app.buttons["swap-selected-cancel"].tap()
        let nights = (27...29).map { app.buttons["swap-night-2026-11-" + String($0)] }
        XCTAssertTrue(nights.allSatisfy { $0.isSelected })
        let edit = app.buttons["swap-selected-more"]
        edit.tap()
        app.buttons["swap-selected-night-2026-11-28"].tap()
        let title = app.staticTexts["swap-selected-title"]
        let dragStart = title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
        dragStart.press(forDuration: 0.08, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.985)))
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        XCTAssertFalse(title.exists)
        XCTAssertEqual(app.staticTexts["swap-month-title"].label, "November 2026")
        XCTAssertTrue(nights.allSatisfy { $0.isSelected })
        XCTAssertEqual(app.staticTexts["swap-cover-count"].label, "Alexis would cover 3 nights.")
        app.buttons["swap-selection-back"].tap()
        XCTAssertEqual(app.staticTexts["swap-month-title"].label, "December 2026")
        addTwoCoverNights(in: app)
        edit.tap()
        XCTAssertEqual(title.label, "Nights Alexis would cover")
        let november = app.staticTexts["November 2026"].firstMatch
        let december = app.staticTexts["December 2026"].firstMatch
        XCTAssertLessThan(november.frame.minY, december.frame.minY)
        app.buttons["swap-selected-night-2026-11-26"].tap()
        app.buttons["swap-selected-done"].tap()
        XCTAssertTrue(app.buttons["swap-night-2026-12-01"].isSelected)
        XCTAssertEqual(app.staticTexts["swap-selected-count"].label, "4 cover nights selected")
        app.buttons["swap-selection-back"].tap()
        XCTAssertEqual(app.buttons["swap-giving"].value as? String, "Nov 25 + 3 more")
        XCTAssertEqual(app.buttons["swap-taking"].value as? String, "Nov 27 + 4 more")
        XCTAssertEqual(app.buttons["swap-children"].value as? String, "All children")
    }

    func testReturnPickerInDarkModeEditsAcrossMonthsAndRestoresTheMonth() {
        let app = launch(november: true, siblingStay: "swap-week")
        app.openFamilySettings()
        app.buttons["Appearance"].tap()
        app.buttons["Dark"].tap()
        app.tabBars.buttons["Calendar"].tap()
        selectPicturedReturnNights(in: app)
        capture("Return month – December in dark mode", in: app)
        let edit = app.buttons["swap-selected-more"]
        let november = app.buttons["swap-selected-night-2026-11-30"]
        let friday = app.buttons["swap-night-2026-12-18"]
        for day in ["14", "15"] { app.buttons["swap-night-2026-12-" + day].tap() }
        edit.tap()
        november.tap()
        XCTAssertTrue(november.exists && !november.isSelected)
        app.buttons["swap-selected-cancel"].tap()
        XCTAssertTrue(friday.isSelected)
        XCTAssertEqual(app.staticTexts["swap-selected-count"].label, "5 return nights selected")
        edit.tap()
        XCTAssertTrue(november.isSelected)
        XCTAssertTrue(app.buttons["swap-selected-night-2026-12-01"].isSelected)
        XCTAssertTrue(app.buttons["swap-selected-night-2026-12-18"].isSelected)
        november.tap()
        for day in ["14", "15"] { app.buttons["swap-selected-night-2026-12-" + day].tap() }
        app.buttons["swap-selected-done"].tap()
        XCTAssertTrue(friday.isSelected)
        XCTAssertEqual(app.staticTexts["swap-selected-count"].label, "2 return nights selected")
        XCTAssertFalse(app.buttons["swap-chip-2026-11-30"].exists)
        XCTAssertTrue(app.buttons["swap-chip-2026-12-01"].isHittable)
        XCTAssertEqual(app.staticTexts["swap-cover-count"].label, "Mom would cover 3 nights.")
        app.buttons["swap-picker-done"].tap()
        XCTAssertTrue(app.navigationBars["Review swap"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["swap-review-headline"].label, "3 nights for 2 nights")
        let rows = expandSwapReview(in: app)
        XCTAssertEqual(rows.allElementsBoundByIndex.map(\.identifier),
                       ["2026-11-23", "2026-11-24", "2026-11-27", "2026-12-01", "2026-12-18"].map { "swap-review-" + $0 })
        compareSubmittedReview("edited return nights three for two", cover: ["2026-11-23", "2026-11-24", "2026-11-27"],
                               returns: ["2026-12-01", "2026-12-18"], in: app, sender: "Dad", recipient: "Mom")
    }

    func testReturnFirstGuidesToCoverThenShowsBothDatesForOneForOne() {
        let app = launch(november: true, siblingStay: "swap-week")
        openNovemberSwap(on: "2026-11-23", in: app)
        app.buttons["swap-taking"].tap()
        let back = app.buttons["swap-selection-back"]
        let forward = app.buttons["swap-picker-done"]
        XCTAssertEqual(back.label, "Back to Swap days")
        XCTAssertFalse(app.staticTexts["swap-cover-count"].exists)
        let returns = app.buttons["swap-night-2026-11-30"]
        returns.tap()
        XCTAssertEqual(forward.label, "Choose cover nights")
        forward.tap()
        XCTAssertTrue(app.staticTexts["Nights for Mom"].waitForExistence(timeout: 4))
        XCTAssertEqual(back.label, "Back to Return nights")
        back.tap()
        XCTAssertTrue(returns.isSelected)
        forward.tap()
        app.buttons["swap-night-2026-11-24"].tap()
        XCTAssertEqual(forward.label, "Review swap")
        forward.tap()
        XCTAssertEqual(app.staticTexts["swap-review-headline"].label, "1 night for 1 night")
        XCTAssertEqual(back.label, "Back to Cover nights")
        back.tap()
        XCTAssertTrue(app.buttons["swap-night-2026-11-24"].isSelected)
        back.tap()
        XCTAssertTrue(returns.isSelected)
        back.tap()
        XCTAssertEqual(app.buttons["swap-giving"].value as? String, "Nov 24")
        XCTAssertEqual(app.buttons["swap-taking"].value as? String, "Nov 30")
        let send = app.buttons["swap-primary"]
        XCTAssertEqual(send.label, "Send request to Mom")
        XCTAssertTrue(send.isEnabled)
        app.buttons["swap-taking"].tap()
        XCTAssertEqual(back.label, "Back to Swap days")
        XCTAssertEqual(app.staticTexts["swap-cover-count"].label, "Mom would cover 1 night.")
        app.buttons["swap-chip-2026-11-30"].tap()
        XCTAssertFalse(app.buttons["swap-selected-more"].exists)
        XCTAssertFalse(forward.isEnabled)
        returns.tap()
        XCTAssertEqual(forward.label, "Done")
        forward.tap()
        XCTAssertTrue(send.isHittable && send.isEnabled)
    }

    func testCoverMonthShowsEffectiveCareAndOpensReturnNightsInDarkMode() {
        let app = launch(november: true, siblingStay: "swap-week")
        app.openFamilySettings()
        app.buttons["Appearance"].tap()
        app.buttons["Dark"].tap()
        app.tabBars.buttons["Calendar"].tap()
        selectPicturedCoverNights(in: app)
        capture("Cover month – November in dark mode", in: app)
        let chip = app.buttons["swap-chip-2026-11-27"]
        chip.tap()
        XCTAssertFalse(app.buttons["swap-night-2026-11-27"].isSelected)
        XCTAssertEqual(app.staticTexts["swap-selected-count"].label, "2 cover nights selected")
        app.buttons["swap-night-2026-11-27"].tap()

        let forward = app.buttons["swap-picker-done"]
        forward.tap()
        XCTAssertTrue(app.staticTexts["Nights for Dad"].waitForExistence(timeout: 4))
        XCTAssertTrue((app.buttons["swap-night-2026-11-23"].value as? String)?.hasPrefix("Unavailable") == true)
        XCTAssertFalse(forward.isEnabled)
        app.buttons["swap-night-2026-11-25"].tap()
        XCTAssertEqual(forward.label, "Review swap")
        let back = app.buttons["swap-selection-back"]
        XCTAssertEqual(back.label, "Back to Cover nights")
        back.tap()
        XCTAssertEqual(back.label, "Back to Swap days")
        back.tap()
        XCTAssertEqual(app.buttons["swap-giving"].value as? String, "Nov 23 + 2 more")
        XCTAssertEqual(app.buttons["swap-taking"].value as? String, "Nov 25")
        app.buttons["swap-giving"].tap()
        XCTAssertEqual(forward.label, "Done")
        XCTAssertTrue(app.buttons["swap-night-2026-11-24"].isSelected)
        app.buttons["swap-night-2026-11-24"].tap()
        forward.tap()
        XCTAssertTrue(app.navigationBars["Adjust schedule"].exists)
        XCTAssertEqual(app.buttons["swap-giving"].value as? String, "Nov 23 + 1 more")
        XCTAssertEqual(app.buttons["swap-taking"].value as? String, "Nov 25")
    }

    func testCoverMonthChipsAndStagedChecklistKeepSplitNightContext() {
        let app = launch(november: true, siblingStay: "swap-week")
        selectPicturedCoverNights(in: app)
        capture("Cover month – November in light mode", in: app)
        app.buttons["swap-night-2026-11-28"].tap()
        app.buttons["swap-night-2026-11-29"].tap()
        app.scrollViews["swap-month-content"].buttons["Next month"].tap()
        let december = app.buttons["swap-night-2026-12-02"]
        december.tap()
        let edit = app.buttons["swap-selected-more"]
        let count = app.staticTexts["swap-selected-count"]
        XCTAssertEqual(count.label, "6 cover nights selected")
        edit.tap()
        XCTAssertTrue(app.buttons["swap-selected-night-2026-11-23"].isSelected)
        let november = app.buttons["swap-selected-night-2026-11-24"]
        november.tap()
        XCTAssertTrue(november.exists && !november.isSelected)
        november.tap()
        XCTAssertTrue(november.isSelected)
        november.tap()
        app.buttons["swap-selected-cancel"].tap()
        XCTAssertTrue(december.isSelected)
        XCTAssertEqual(count.label, "6 cover nights selected")
        edit.tap()
        XCTAssertTrue(november.isSelected)
        for number in [24, 28, 29] { app.buttons["swap-selected-night-2026-11-" + String(number)].tap() }
        app.buttons["swap-selected-done"].tap()
        XCTAssertTrue(december.isSelected)
        XCTAssertEqual(count.label, "3 cover nights selected")
        XCTAssertFalse(edit.exists)
        app.scrollViews["swap-month-content"].buttons["Previous month"].tap()
        XCTAssertFalse(app.buttons["swap-night-2026-11-24"].isSelected)
        app.buttons["swap-selection-back"].tap()
        XCTAssertEqual(app.buttons["swap-giving"].value as? String, "Nov 23 + 2 more")

        app.buttons["swap-children"].tap()
        app.buttons["Riley"].tap()
        submitPicker(in: app)
        app.buttons["swap-giving"].tap()
        let split = app.buttons["swap-night-2026-11-28"]
        XCTAssertTrue(split.label.contains("Split night"))
        XCTAssertTrue(controlText(split).localizedCaseInsensitiveContains("unavailable"))
        split.tap()
        let reason = app.staticTexts["swap-month-inspection-reason"]
        XCTAssertEqual(reason.label, "Riley is with Mom.")
        XCTAssertFalse(split.isSelected)
        XCTAssertFalse(app.buttons["swap-picker-done"].isEnabled)
        XCTAssertEqual(count.label, "3 cover nights selected")

        app.buttons["swap-selection-back"].tap()
        app.buttons["swap-taking"].tap()
        XCTAssertFalse(reason.exists)
        let returnNight = app.buttons["swap-night-2026-11-25"]
        XCTAssertTrue(returnNight.label.contains("Split night"))
        returnNight.tap()
        XCTAssertEqual(reason.label, "Riley is with Dad.")
        XCTAssertFalse(returnNight.isSelected)
        XCTAssertFalse(app.buttons["swap-picker-done"].isEnabled)
        XCTAssertEqual(app.staticTexts["swap-cover-count"].label, "Mom would cover 3 nights.")
    }

    func testOvernightUsesAnExplicitChildAndReturnsToTheSwapDraft() {
        let app = launch(november: true, siblingStay: "swap")
        openNovemberSwap(in: app)
        selectSwapNights(["2026-11-12"], side: "swap-taking", in: app)
        let types = app.segmentedControls["swap-request-type"]
        XCTAssertTrue(types.waitForExistence(timeout: 4))
        XCTAssertEqual(types.buttons.allElementsBoundByIndex.map(\.label), ["Swap days", "Change nights", "Pickup/drop-off"])
        XCTAssertTrue(types.buttons["Pickup/drop-off"].isEnabled)
        types.buttons["Change nights"].tap()
        XCTAssertTrue(app.buttons["overnight-children"].waitForExistence(timeout: 4))
        app.buttons["overnight-children"].tap()
        XCTAssertTrue(app.buttons["Select all"].exists)
        app.buttons["Cancel"].tap()
        types.buttons["Swap days"].tap()
        XCTAssertEqual(app.buttons["swap-children"].value as? String, "Everett, Avery")
        XCTAssertTrue(controlText(app.buttons["swap-taking"]).contains("Nov 12"))
        XCTAssertEqual(app.buttons["swap-giving"].value as? String, "No nights selected")
    }

    func testOneForOneSwapPersistsOnePendingRequestUntilTheOtherParentApproves() {
        let app = launch(november: true, siblingStay: "swap")
        openNovemberSwap(in: app)
        XCTAssertEqual(app.buttons["swap-children"].value as? String, "Everett, Avery")
        let cover = app.buttons["swap-giving"]
        let returns = app.buttons["swap-taking"]
        XCTAssertLessThan(cover.frame.midY, returns.frame.midY)
        XCTAssertTrue(app.staticTexts["Nights to swap"].exists)
        XCTAssertEqual(cover.label, "Nights for Alexis")
        XCTAssertEqual(returns.label, "Nights for Patrick")
        XCTAssertEqual(cover.value as? String, "No nights selected")
        XCTAssertEqual(returns.value as? String, "No nights selected")
        XCTAssertTrue(app.staticTexts["The schedule changes when Alexis accepts."].exists)
        let send = app.buttons["swap-primary"]
        XCTAssertFalse(send.isEnabled)
        let november12 = app.buttons["swap-night-2026-11-12"]
        let november19 = app.buttons["swap-night-2026-11-19"]
        cover.tap()
        XCTAssertTrue(app.staticTexts["Nights for Alexis"].exists)
        XCTAssertTrue((november12.value as? String)?.hasPrefix("Unavailable") == true)
        XCTAssertTrue(november19.isEnabled)
        november19.tap()
        let forward = app.buttons["swap-picker-done"]
        XCTAssertEqual(forward.label, "Choose return nights")
        forward.tap()
        XCTAssertTrue(app.staticTexts["Nights for Patrick"].exists)
        XCTAssertTrue(november12.isEnabled)
        november12.tap()
        XCTAssertTrue((november19.value as? String)?.hasPrefix("Unavailable") == true)
        app.buttons["swap-picker-done"].tap()
        XCTAssertEqual(app.staticTexts["swap-review-headline"].label, "1 night for 1 night")
        let reviewedSend = app.buttons["swap-review-send"]
        XCTAssertEqual(reviewedSend.label, "Send request to Alexis")
        XCTAssertTrue(reviewedSend.isEnabled)
        capture("Review swap – one night each in light mode", in: app)
        reviewedSend.doubleTap()
        verifySentSwap(to: "Alexis", in: app)
        app.openHomeTab()
        let pending = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'home-request-'"))
        bringIntoView(pending.firstMatch, in: app)
        XCTAssertEqual(pending.count, 1)
        pending.firstMatch.tap()
        let receipt = app.navigationBars["Swap request"]
        XCTAssertTrue(receipt.waitForExistence(timeout: 5))
        let expanded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            receipt.frame.minY < app.frame.height / 4
        }, object: nil)
        let expansion = XCTWaiter.wait(for: [expanded], timeout: 4)
        if expansion != .completed { capture("One-for-one receipt height", in: app) }
        XCTAssertEqual(expansion, .completed, "Receipt header: \(receipt.frame), window: \(app.frame)")
        checkNovemberRequestCaregivers(in: app)
        XCTAssertEqual(app.staticTexts["schedule-request-status"].label, "Waiting for Alexis")
        app.buttons["schedule-request-close"].tap()
        app.tabBars.buttons["Calendar"].tap()
        chooseCalendarChild("Everett", in: app)
        XCTAssertTrue(app.buttons["calendar-day-2026-11-12"].label.contains("Alexis"))
        XCTAssertTrue(app.buttons["calendar-day-2026-11-19"].label.contains("Patrick"))

        approvePersistedSwapAsAlexis(in: app)
        for child in ["Everett", "Avery"] {
            if child != "Everett" { chooseCalendarChild(child, in: app) }
            XCTAssertTrue(app.buttons["calendar-day-2026-11-12"].label.contains("Patrick"))
            XCTAssertTrue(app.buttons["calendar-day-2026-11-19"].label.contains("Alexis"))
            XCTAssertTrue(app.buttons["calendar-day-2026-11-13"].label.contains("Alexis"))
        }
    }

    func testSwapWithoutAConnectedRecipientExplainsHowToSendOnce() {
        let app = launch(november: true, siblingStay: "swap", singleParent: true)
        chooseCalendarChild("Everett", in: app)
        app.buttons["calendar-day-2026-11-19"].tap()
        dayAdjust(app).tap()
        XCTAssertTrue(app.navigationBars["Adjust schedule"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["swap-children"].value as? String, "Everett")
        let cover = app.buttons["swap-giving"]
        let returns = app.buttons["swap-taking"]
        XCTAssertEqual(cover.label, "Nights for Co-parent")
        XCTAssertEqual(returns.label, "Nights for Patrick")
        XCTAssertEqual(cover.value as? String, "No nights selected")
        XCTAssertEqual(returns.value as? String, "No nights selected")
        let hint = app.staticTexts.matching(NSPredicate(format: "label == %@", "Connect a co-parent to send a swap request"))
        XCTAssertEqual(hint.count, 1)
        XCTAssertTrue(hint.firstMatch.isHittable)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'The schedule changes when'")).firstMatch.exists)
        XCTAssertFalse(app.buttons["swap-primary"].isEnabled)
        capture("Swap days – sole parent with empty selections", in: app)
    }

    func testSendingSwapForOtherStaysReturnsToTheSelectedCalendarDate() {
        let app = launch(november: true, siblingStay: "swap", calendarNow: "2026-11-13T18:00:00Z")
        openNovemberSwap(in: app)
        selectSwapNights(["2026-11-30"], side: "swap-taking", in: app)
        selectSwapNights(["2026-12-03"], side: "swap-giving", in: app)
        app.buttons["swap-primary"].tap()
        verifySentSwap(to: "Alexis", in: app)
        XCTAssertTrue(app.buttons["calendar-day-2026-11-13"].isSelected)
        app.buttons["calendar-day-2026-11-13"].tap()
        XCTAssertTrue(app.staticTexts["calendar-day-title"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-pending-'")).firstMatch.exists)
    }

    func testEditSelectedNightsAcrossMonthsThenReviewThreeForThree() {
        let app = launch(november: true, siblingStay: "swap")
        app.openFamilySettings()
        app.buttons["Appearance"].tap()
        app.buttons["Dark"].tap()
        app.tabBars.buttons["Calendar"].tap()
        openNovemberSwap(in: app)
        selectSwapNights(["2026-11-12"], side: "swap-taking", in: app)
        selectSwapNights(["2026-11-19"], side: "swap-giving", in: app)
        capture("Swap days – one night each in dark mode", in: app)

        selectSwapNights(["2026-11-20", "2026-12-03"], side: "swap-giving", in: app)
        selectSwapNights(["2026-11-13", "2026-11-14", "2026-11-30", "2026-12-01"], side: "swap-taking", in: app)
        app.buttons["swap-taking"].tap()
        let edit = app.buttons["swap-selected-more"]
        XCTAssertEqual(app.staticTexts["swap-selected-count"].label, "5 return nights selected")
        edit.tap()
        let extraNight = app.buttons["swap-selected-night-2026-11-13"]
        XCTAssertTrue(extraNight.isSelected)
        XCTAssertTrue(app.buttons["swap-selected-night-2026-12-01"].isSelected)
        extraNight.tap()
        app.buttons["swap-selected-night-2026-11-14"].tap()
        app.buttons["swap-selected-done"].tap()
        XCTAssertEqual(app.staticTexts["swap-selected-count"].label, "3 return nights selected")
        XCTAssertTrue(app.buttons["swap-night-2026-11-12"].isSelected)
        XCTAssertFalse(app.buttons["swap-night-2026-11-13"].isSelected)
        app.buttons["swap-picker-done"].tap()
        XCTAssertEqual(app.buttons["swap-giving"].value as? String, "Nov 19 + 2 more")
        XCTAssertEqual(app.buttons["swap-taking"].value as? String, "Nov 12 + 2 more")
        let review = app.buttons["swap-primary"]
        XCTAssertEqual(review.label, "Review swap")
        capture("Swap days – three nights each in dark mode", in: app)
        review.tap()
        XCTAssertEqual(app.staticTexts["swap-review-headline"].label, "3 nights for 3 nights")
        let rows = expandSwapReview(in: app)
        let dates = ["2026-11-12", "2026-11-19", "2026-11-20", "2026-11-30", "2026-12-01", "2026-12-03"]
        XCTAssertEqual(rows.allElementsBoundByIndex.map(\.identifier), dates.map { "swap-review-" + $0 })
        capture("Swap review – three nights each across November and December", in: app)
        compareSubmittedReview("edited cross month three for three", cover: ["2026-11-19", "2026-11-20", "2026-12-03"],
                               returns: ["2026-11-12", "2026-11-30", "2026-12-01"], in: app)
    }

    func testUnequalCrossMonthSwapKeepsDatesAndChronologicalReviewInDarkMode() {
        let app = launch(november: true, siblingStay: "swap")
        app.openFamilySettings()
        app.buttons["Appearance"].tap()
        app.buttons["Dark"].tap()
        app.tabBars.buttons["Calendar"].tap()
        openNovemberSwap(in: app)
        selectSwapNights(["2026-11-12", "2026-11-30", "2026-12-01"], side: "swap-taking", in: app)
        selectSwapNights(["2026-11-19", "2026-12-03"], side: "swap-giving", in: app)
        XCTAssertEqual(app.buttons["swap-taking"].value as? String, "Nov 12 + 2 more")
        XCTAssertEqual(app.buttons["swap-giving"].value as? String, "Nov 19 + 1 more")
        app.buttons["swap-taking"].tap()
        XCTAssertTrue(app.buttons["swap-night-2026-11-12"].isSelected)
        app.scrollViews["swap-month-content"].buttons["Next month"].tap()
        app.scrollViews["swap-month-content"].buttons["Previous month"].tap()
        XCTAssertTrue(app.buttons["swap-night-2026-11-12"].isSelected)
        app.buttons["swap-selection-back"].tap()
        let review = app.buttons["swap-primary"]
        XCTAssertEqual(review.label, "Review swap")
        capture("Swap days – three nights for two in dark mode", in: app)
        review.tap()
        XCTAssertEqual(app.staticTexts["swap-review-headline"].label, "2 nights for 3 nights")
        let rows = expandSwapReview(in: app)
        let expected = ["2026-11-12", "2026-11-19", "2026-11-30", "2026-12-01", "2026-12-03"]
        XCTAssertEqual(rows.allElementsBoundByIndex.map(\.identifier), expected.map { "swap-review-" + $0 })
        for (index, date) in expected.enumerated() {
            let description = controlText(rows.element(boundBy: index))
            let taking = ["2026-11-12", "2026-11-30", "2026-12-01"].contains(date)
            let parts = description.lowercased().components(separatedBy: "proposed")
            XCTAssertEqual(parts.count, 2, description)
            XCTAssertTrue(parts.first?.contains(taking ? "alexis" : "patrick") == true, date + ": " + description)
            XCTAssertTrue(parts.last?.contains(taking ? "patrick" : "alexis") == true, date + ": " + description)
        }
        capture("Swap review – cross-month nights in dark mode", in: app)
        app.buttons["swap-selection-back"].tap()
        XCTAssertEqual(app.buttons["swap-giving"].value as? String, "Nov 19 + 1 more")
        review.tap()
        compareSubmittedReview("unequal cross month two for three", cover: ["2026-11-19", "2026-12-03"],
                               returns: ["2026-11-12", "2026-11-30", "2026-12-01"], in: app)
        approvePersistedSwapAsAlexis(in: app)
        for child in ["Everett", "Avery"] {
            if child != "Everett" { chooseCalendarChild(child, in: app) }
            for date in ["2026-11-12", "2026-11-30"] {
                XCTAssertTrue(app.buttons["calendar-day-" + date].label.contains("Patrick"), child + " " + date)
            }
            XCTAssertTrue(app.buttons["calendar-day-2026-11-19"].label.contains("Alexis"), child)
            XCTAssertTrue(app.buttons["calendar-day-2026-11-13"].label.contains("Alexis"), child)
            app.buttons["Next month"].tap()
            XCTAssertTrue(app.buttons["calendar-day-2026-12-01"].label.contains("Patrick"), child)
            XCTAssertTrue(app.buttons["calendar-day-2026-12-02"].label.contains("Alexis"), child)
            XCTAssertTrue(app.buttons["calendar-day-2026-12-03"].label.contains("Alexis"), child)
            XCTAssertTrue(app.buttons["calendar-day-2026-12-04"].label.contains("Patrick"), child)
            app.buttons["Previous month"].tap()
        }
    }

    func testChangingChildrenIdentifiesIneligibleNightsAndKeepsTheCalendarFilter() {
        let app = launch(november: true, largeText: true, siblingStay: "swap")
        openNovemberSwap(in: app)
        XCTAssertTrue(app.buttons["swap-request-type"].exists)
        let taking = app.buttons["swap-taking"]
        let giving = app.buttons["swap-giving"]
        bringIntoView(taking, in: app)
        selectSwapNights(["2026-11-12"], side: "swap-taking", in: app)
        bringIntoView(giving, in: app)
        selectSwapNights(["2026-11-19"], side: "swap-giving", in: app)
        let children = app.buttons["swap-children"]
        for _ in 0..<4 where !children.isHittable { app.swipeDown() }
        children.tap()
        checkChild("Riley", selected: false, in: app)
        app.buttons["Riley"].tap()
        submitPicker(in: app)
        let invalid = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'swap-validation'")).firstMatch
        bringIntoView(invalid, in: app)
        XCTAssertTrue(invalid.exists)
        let message = controlText(invalid)
        XCTAssertTrue(message.contains("Riley") && (message.contains("12") || message.contains("19")), message)
        XCTAssertFalse(app.buttons["swap-primary"].isEnabled)
        for _ in 0..<4 where !children.isHittable { app.swipeDown() }
        XCTAssertEqual(children.value as? String, "All children")
        children.tap()
        app.buttons["Riley"].tap()
        submitPicker(in: app)
        XCTAssertTrue(app.buttons["swap-primary"].isEnabled)
        bringIntoView(giving, in: app)
        XCTAssertTrue(controlText(giving).contains("Nov 19"))
        giving.tap()
        app.buttons["swap-selection-close"].tap()
        XCTAssertTrue(app.buttons["calendar-day-2026-11-13"].isSelected)
        let picker = app.buttons["calendar-child-picker"]
        for _ in 0..<6 where !picker.exists || !picker.isHittable { app.swipeDown() }
        XCTAssertEqual(picker.value as? String, "All children")
    }

    func testFourChildStayShowsSingleDepartureAndPreselectsEveryoneForSwap() throws {
        let app = launch(november: true, siblingStay: "four-children", calendarNow: "2026-11-25T18:00:00Z")
        app.openFamilySettings()
        app.buttons["Appearance"].tap()
        app.buttons["Dark"].tap()
        app.buttons["Accent color"].tap()
        app.buttons["Blue"].tap()
        app.tabBars.buttons["Calendar"].tap()
        let selected = app.buttons["calendar-day-2026-11-25"]
        let overnightBand = try pixelBounds(in: selected) { red, green, blue in
            blue > red + 15 && blue > green + 7
        }
        selected.tap()
        let names = ["Everett", "Elijah", "Jordon", "Julio"]
        let stay = stayHeading("Patrick", children: names, in: app)
        let direct = dayAdjust(app, children: names)
        XCTAssertTrue(stay.waitForExistence(timeout: 5))
        let dayTitle = app.staticTexts["calendar-day-title"]
        func restingHeight(of header: XCUIElement) -> CGFloat {
            var lastY: CGFloat?
            var stableSince = Date()
            let stable = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                let y = header.frame.minY
                if let lastY, abs(y - lastY) <= 1 {
                    return Date().timeIntervalSince(stableSince) >= 0.8
                }
                lastY = y
                stableSince = Date()
                return false
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [stable], timeout: 5), .completed)
            return header.frame.minY
        }
        let dayY = restingHeight(of: dayTitle)
        XCTAssertTrue(direct.isHittable)
        XCTAssertFalse(app.buttons["calendar-stay-child"].exists)
        XCTAssertGreaterThanOrEqual(direct.frame.height, 44)
        XCTAssertGreaterThanOrEqual(direct.frame.minY, stay.frame.maxY)
        let event = eventRow("Thanksgiving Break", in: app)
        XCTAssertTrue(event.isHittable)
        XCTAssertTrue(event.label.contains("All day · All children"))
        let add = app.buttons["calendar-day-add-event"]
        XCTAssertTrue(add.isHittable)
        XCTAssertGreaterThanOrEqual(add.frame.height, 44)
        XCTAssertLessThanOrEqual(add.frame.maxY, event.frame.minY)
        func verifyHeight(_ header: XCUIElement, near original: CGFloat) {
            let restored = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                header.exists && abs(header.frame.minY - original) <= 2
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 5), .completed,
                           "Original header at \(original), restored to \(header.frame.minY)")
        }
        capture("November 25 Day details with Patrick", in: app)
        direct.tap()
        let back = app.buttons["swap-back"]
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        XCTAssertEqual(back.label, "Back to Day")
        XCTAssertEqual(app.buttons["swap-children"].value as? String, "All children")
        back.tap()
        verifyHeight(dayTitle, near: dayY)
        XCTAssertFalse(app.descendants(matching: .any)["calendar-pickup"].firstMatch.exists)

        app.openWeeklyHandoff(on: "2026-11-27")
        let bar = app.navigationBars["Stay details"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        let stayWeek = app.scrollViews["calendar-stay-content"]
        for key in ["2026-11-27", "2026-11-28"] {
            XCTAssertTrue((stayWeek.buttons["week-date-" + key].value as? String)?.contains("Alexis") == true)
        }
        let children = app.descendants(matching: .any)["calendar-stay-child"].firstMatch
        XCTAssertEqual(children.label, "2 nights with Alexis")
        XCTAssertEqual(children.value as? String, "For " + names.formatted(.list(type: .and)))
        let pickups = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'stay-pickup-'"))
        XCTAssertEqual(pickups.count, 1)
        let pickup = pickups.firstMatch
        XCTAssertEqual(pickup.identifier, "stay-pickup-2026-11-29")
        XCTAssertEqual(pickup.label.replacingOccurrences(of: "\u{202F}", with: " "),
                       "Alexis drops the children off on Sun, Nov 29 at 9:00 AM")
        let adjust = app.buttons["calendar-stay-adjust"]
        XCTAssertTrue(adjust.isHittable)
        let content = app.scrollViews["calendar-stay-content"]
        for _ in 0..<4 where pickup.frame.maxY > content.frame.maxY { content.swipeUp() }
        XCTAssertTrue(pickup.isHittable)
        XCTAssertLessThanOrEqual(pickup.frame.maxY, min(content.frame.maxY, adjust.frame.minY) + 1)
        let stayHeaderY = restingHeight(of: bar)
        capture("November 27 Stay details with Alexis", in: app)
        adjust.tap()
        let swap = app.navigationBars["Adjust schedule"]
        XCTAssertTrue(swap.waitForExistence(timeout: 5))
        let requestChildren = app.buttons["swap-children"]
        XCTAssertEqual(requestChildren.value as? String, "All children")
        requestChildren.tap()
        for name in names { checkChild(name, selected: true, in: app) }
        submitPicker(in: app)
        XCTAssertEqual(back.label, "Back to Stay")
        back.tap()
        verifyHeight(bar, near: stayHeaderY)
        app.buttons["calendar-stay-back"].tap()
        XCTAssertTrue(app.staticTexts["calendar-day-title"].waitForExistence(timeout: 5))
        app.buttons["calendar-day-close"].tap()
        app.buttons["calendar-mode-month"].tap()
        XCTAssertTrue(selected.isSelected)
        // Today is centered above this cell. Sample the trailing edge of its band to isolate the outline.
        let width = selected.frame.width
        let outline = try pixelBounds(in: selected, horizontalRange: (width - 3)..<(width - 1)) {
            red, green, blue in min(red, green, blue) > 223
        }
        XCTAssertEqual(outline.minY, overnightBand.minY, accuracy: 1)
        XCTAssertEqual(outline.maxY, overnightBand.maxY, accuracy: 1)
        XCTAssertEqual(app.buttons["calendar-child-picker"].value as? String, "All children")

        chooseCalendarChild("Everett", in: app)
        selected.tap()
        let filteredAdjust = dayAdjust(app, children: ["Everett"])
        XCTAssertTrue(filteredAdjust.waitForExistence(timeout: 5))
        filteredAdjust.tap()
        XCTAssertEqual(app.buttons["swap-children"].value as? String, "Everett")
        XCTAssertEqual(back.label, "Back to Day")
        back.tap()
        XCTAssertTrue(stayHeading("Patrick", children: ["Everett"], in: app).exists)
        app.buttons["calendar-day-close"].tap()
        app.buttons["calendar-mode-week"].tap()
        app.buttons["week-heading-2026-11-25"].tap()
        XCTAssertEqual(children.value as? String, "For Everett")
        filteredAdjust.tap()
        XCTAssertEqual(app.buttons["swap-children"].value as? String, "Everett")
        XCTAssertEqual(back.label, "Back to Day")
        back.tap()
        app.buttons["calendar-day-close"].tap()
        app.buttons["calendar-mode-month"].tap()
        XCTAssertTrue(selected.isSelected)
        XCTAssertEqual(app.buttons["calendar-child-picker"].value as? String, "Everett")
    }

    func testPendingSiblingChangeReopensSenderStatusAndRecipientReviewFromSharedStay() {
        for sender in ["self", "other"] {
            let app = launch(november: true, pendingCustody: sender, siblingStay: "shared")
            chooseCalendarChild("Avery", in: app)
            let pending = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-stay-pending-'"))
            app.buttons["calendar-day-2026-11-12"].tap()
            app.openWeeklyHandoffFromDay(on: "2026-11-12")
            XCTAssertTrue(app.buttons["calendar-stay-close"].waitForExistence(timeout: 4))
            XCTAssertEqual(pending.count, 0)
            app.buttons["calendar-stay-close"].tap()
            app.buttons["calendar-mode-month"].tap()
            app.buttons["calendar-day-2026-11-07"].tap()
            app.openWeeklyHandoffFromDay(on: "2026-11-04")
            XCTAssertTrue(pending.firstMatch.waitForExistence(timeout: 4))
            let adjust = app.buttons["calendar-stay-adjust"]
            let visible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                pending.firstMatch.isHittable && pending.firstMatch.frame.maxY <= adjust.frame.minY + 1
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 4), .completed)
            if sender == "self" { capture("Stay with pending sibling request in light mode", in: app) }
            pending.firstMatch.tap()
            let review = app.navigationBars["Schedule request"]
            XCTAssertTrue(review.waitForExistence(timeout: 4))
            XCTAssertEqual(app.buttons["Withdraw request"].exists, sender == "self")
            XCTAssertEqual(app.buttons["Approve"].exists, sender == "other")
            app.buttons["schedule-request-back"].tap()
            XCTAssertTrue(pending.firstMatch.waitForExistence(timeout: 4))
            app.terminate()
        }
    }

    func testRecordedPickupTimeAndLocationAgreeInWeekAndStayAtLargestText() throws {
        let app = launch(november: true, pickup: true, largeText: true)
        chooseCalendarChild("Everett", in: app)
        let first = app.buttons["calendar-day-2026-11-01"]
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        first.tap()
        let labels = app.weekHandoffLabelsRestoringDay(on: "2026-11-01")
        let terms = ["Everett", "Mom picks up", "Oak Street Library", "9:00"]
        XCTAssertTrue(labels.contains { label in terms.allSatisfy(label.contains) }, labels.description)
        XCTAssertFalse(app.buttons["Finish schedule setup"].exists)
        let addEvent = app.buttons["calendar-day-add-event"]
        bringIntoView(addEvent, in: app)
        XCTAssertTrue(addEvent.isHittable)
        capture("Day details and events at largest text", in: app)
        app.openWeeklyHandoffFromDay(on: "2026-11-01")
        let samePickup = app.descendants(matching: .any)["stay-pickup-2026-11-01"].firstMatch
        XCTAssertTrue(samePickup.waitForExistence(timeout: 5))
        XCTAssertTrue(samePickup.label.contains("9:00"), samePickup.label)
        XCTAssertTrue(samePickup.label.contains("Oak Street Library"), samePickup.label)
        let child = app.descendants(matching: .any)["calendar-stay-child"].firstMatch
        XCTAssertTrue([child.label, child.value as? String ?? ""].joined(separator: " ").contains("Everett"))
        app.buttons["calendar-stay-back"].tap()
        bringIntoView(addEvent, in: app)
        XCTAssertTrue(addEvent.isHittable)
        addEvent.tap()
        XCTAssertTrue(app.navigationBars["New event"].waitForExistence(timeout: 4))
        app.buttons["Cancel"].tap()
        let close = app.buttons["calendar-day-close"]
        let closeReady = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: close)
        XCTAssertEqual(XCTWaiter.wait(for: [closeReady], timeout: 4), .completed)
        close.tap()
        XCTAssertTrue(first.waitForExistence(timeout: 5))
    }

    func testNovemberCalendarBandsEventsClosureAndChildFilter() throws {
        let app = launch(november: true)
        chooseCalendarChild("Everett", in: app)
        let heading = app.staticTexts["November 2026"]
        XCTAssertTrue(heading.waitForExistence(timeout: 8))
        XCTAssertTrue(app.tabBars.buttons["Calendar"].isSelected)
        XCTAssertFalse(app.buttons["Today"].exists)
        let mom = app.descendants(matching: .any)["custody-key-self"].firstMatch
        let dad = app.descendants(matching: .any)["custody-key-other"].firstMatch
        XCTAssertTrue(mom.label.contains("Mom"))
        XCTAssertTrue(dad.label.contains("Dad"))
        XCTAssertLessThanOrEqual(heading.frame.maxY, mom.frame.minY + 2)
        let month = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "calendar-day-2026-11-"))
        XCTAssertEqual(month.count, 30)
        func date(_ number: Int) -> XCUIElement { app.buttons[String(format: "calendar-day-2026-11-%02d", number)] }
        let momDays = Set([1, 2, 3, 12, 13, 14, 15, 16, 17, 18, 22, 23, 24, 29, 30])
        let events = [10: "School conference", 19: "Soccer practice", 24: "Class celebration"]
        for number in 1...30 {
            let element = date(number)
            let label = element.label
            let expectedDate = try Date(String(format: "2026-11-%02d", number), strategy: .iso8601.year().month().day())
            var format = Date.FormatStyle().weekday(.wide).month(.wide).day().year()
            format.timeZone = .gmt
            XCTAssertTrue(label.contains(expectedDate.formatted(format)), label)
            XCTAssertTrue(label.contains(momDays.contains(number) ? "Mom" : "Dad"), label)
            for (eventDate, title) in events { XCTAssertEqual(label.contains(title), eventDate == number, label) }
            XCTAssertEqual(label.contains("Thanksgiving recess"), (25...27).contains(number), label)
            XCTAssertFalse(element.isSelected)
        }
        let capsule = closureBand(from: "2026-11-25", through: "2026-11-27", in: app)
        XCTAssertTrue(capsule.exists)
        XCTAssertEqual(capsule.label, "Thanksgiving recess")
        XCTAssertEqual(capsule.frame.minX, date(25).frame.minX, accuracy: 2)
        XCTAssertEqual(capsule.frame.maxX, date(27).frame.maxX, accuracy: 2)
        XCTAssertLessThanOrEqual(capsule.frame.maxX, date(28).frame.minX + 2)
        let children = app.buttons["calendar-child-picker"]
        XCTAssertLessThanOrEqual(children.frame.maxY, heading.frame.minY)
        capture("November 2026 Calendar tab", in: app)

        date(10).tap()
        XCTAssertTrue(eventRow("School conference", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(date(10).isSelected)
        app.buttons["calendar-day-close"].tap()
        children.tap()
        app.buttons["Avery"].tap()
        XCTAssertTrue(date(10).isSelected)
        XCTAssertFalse(capsule.exists)
        XCTAssertTrue(date(10).label.contains("Unscheduled"))
        XCTAssertFalse(date(10).label.contains("School conference"))
        XCTAssertTrue(date(16).label.contains("Piano lesson"))
        app.buttons["Calendar options"].tap()
        app.buttons["Custody"].tap()
        date(16).tap()
        XCTAssertTrue(app.buttons["Finish schedule setup"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["calendar-stay-child"].firstMatch.exists)
        XCTAssertTrue(eventRow("Piano lesson", in: app).exists)
        capture("Unscheduled child day", in: app)
    }

    func testSixRowMonthKeepsTheLastDateInTheFirstColumn() {
        continueAfterFailure = false
        let app = launch(november: true)
        let next = app.buttons["Next month"]
        let previous = app.buttons["Previous month"]
        XCTAssertTrue(next.waitForExistence(timeout: 8))
        chooseCalendarChild("Everett", in: app)
        next.tap()
        XCTAssertTrue(app.staticTexts["December 2026"].waitForExistence(timeout: 5))
        let decemberNext = next.frame
        let decemberPrevious = previous.frame
        next.tap()
        XCTAssertTrue(app.staticTexts["January 2027"].waitForExistence(timeout: 5))
        XCTAssertEqual(next.frame, decemberNext)
        XCTAssertEqual(previous.frame, decemberPrevious)
        let first = app.buttons["calendar-day-2027-01-01"]
        let final = app.buttons["calendar-day-2027-01-31"]
        XCTAssertTrue(final.isHittable)
        let columnWidth = (app.frame.width - 32) / 7
        for (column, number) in (3...9).enumerated() {
            let cell = app.buttons["calendar-day-2027-01-0" + String(number)]
            XCTAssertEqual(cell.frame.midX, app.frame.minX + 16 + (CGFloat(column) + 0.5) * columnWidth, accuracy: 1)
            XCTAssertEqual(cell.frame.width, columnWidth, accuracy: 1)
        }
        XCTAssertEqual(final.frame.minX, app.buttons["calendar-day-2027-01-03"].frame.minX, accuracy: 1)
        XCTAssertGreaterThanOrEqual(final.frame.midY - first.frame.midY, first.frame.height * 4.9)
        capture("Six-row January calendar", in: app)
        final.tap()
        XCTAssertTrue(app.staticTexts["calendar-day-title"].label.contains("January 31"))
        app.buttons["calendar-day-close"].tap()
        XCTAssertTrue(final.isSelected)
        previous.tap()
        XCTAssertTrue(app.staticTexts["December 2026"].exists)
        XCTAssertEqual(app.buttons["calendar-child-picker"].value as? String, "Everett")
        let decemberDate = app.buttons["calendar-day-2026-12-31"]
        XCTAssertFalse(decemberDate.isSelected)
        decemberDate.tap()
        XCTAssertTrue(app.staticTexts["calendar-day-title"].label.contains("December 31"))
    }

    private func nameLocalParent(in app: XCUIApplication) {
        let row = app.buttons["schedule-first-parent"]
        XCTAssertEqual(row.value as? String, "Add parent name")
        row.tap()
        let field = app.textFields["schedule-parent-first-name"]
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        field.typeText("Patrick\n")
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        XCTAssertEqual(row.value as? String, "Patrick")
    }

    func testSaveCustodyScheduleHighlightMonthAndRelaunch() throws {
        let app = launch()
        let next = app.buttons["Next month"]
        XCTAssertTrue(next.waitForExistence(timeout: 8))
        let calendar = Calendar.current
        let start = try XCTUnwrap(calendar.dateInterval(of: .month, for: Date.now)?.start)
        for offset in 0..<7 {
            let date = try XCTUnwrap(calendar.date(byAdding: .day, value: offset, to: start))
            let button = app.buttons[dayKey(date)]
            XCTAssertTrue(button.exists)
            XCTAssertTrue(button.label.contains(date.formatted(.dateTime.weekday(.wide).month(.wide).day().year())))
            XCTAssertTrue(button.label.contains("Unscheduled"))
        }
        next.tap()
        app.buttons["Previous month"].tap()
        app.buttons[dayKey(.now)].tap()
        app.buttons["Finish schedule setup"].tap()
        XCTAssertTrue(app.staticTexts["Custody schedule"].waitForExistence(timeout: 5))
        nameLocalParent(in: app)
        app.buttons["schedule-initial-pickup"].tap()
        XCTAssertTrue(app.datePickers["schedule-pickup-time"].waitForExistence(timeout: 4))
        app.buttons["Done"].tap()
        app.buttons["Save schedule"].tap()
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        let caregiver = app.descendants(matching: .any)["custody-key-self"].firstMatch.label.replacingOccurrences(of: "Calendar key, ", with: "")
        XCTAssertFalse(caregiver.isEmpty)
        next.tap()
        let scheduled = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "calendar-day-")).allElementsBoundByIndex
        XCTAssertTrue(scheduled.contains { $0.label.contains(caregiver) })
        XCTAssertTrue(scheduled.contains { $0.label.contains("Co-parent") })
        capture("Saved custody calendar", in: app)
        app.terminate()
        app.launchCalendar()
        app.buttons[dayKey(.now)].tap()
        let labels = app.weekHandoffLabelsRestoringDay(on: String(dayKey(.now).suffix(10)))
        let terms = ["5:00", "Sam", caregiver + " picks up"]
        XCTAssertTrue(labels.contains { label in terms.allSatisfy(label.contains) }, labels.description)
        XCTAssertTrue(stayHeading(caregiver, children: ["Sam"], in: app).exists)
        app.openWeeklyHandoffFromDay(on: String(dayKey(.now).suffix(10)))
        let stayPickupID = dayKey(.now).replacingOccurrences(of: "calendar-day-", with: "stay-pickup-")
        let stayPickup = app.descendants(matching: .any)[stayPickupID].firstMatch
        XCTAssertTrue(stayPickup.waitForExistence(timeout: 5))
        XCTAssertTrue(stayPickup.label.contains("5:00"), stayPickup.label)
        XCTAssertTrue(stayPickup.label.contains("Driver not set"), stayPickup.label)
        XCTAssertFalse(app.staticTexts["Saved on this iPhone"].exists)
        app.buttons["calendar-stay-back"].tap()
        app.buttons["calendar-day-close"].tap()
        app.buttons["Calendar options"].tap()
        XCTAssertTrue(app.buttons["Edit schedule"].exists)
    }

    func testUnfinishedRotationResumesWithoutApplyingIt() {
        let app = launch()
        app.buttons[dayKey(.now)].tap()
        app.buttons["Finish schedule setup"].tap()
        app.buttons["schedule-pattern"].tap()
        app.buttons["Alternating weeks"].tap()
        app.buttons["Close"].tap()
        app.terminate()
        app.launchCalendar()
        app.buttons[dayKey(.now)].tap()
        XCTAssertTrue(app.buttons["Finish schedule setup"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.descendants(matching: .any)["calendar-stay-child"].firstMatch.exists)
        app.buttons["Finish schedule setup"].tap()
        XCTAssertEqual(app.buttons["schedule-pattern"].value as? String, "Alternating weeks")
    }

    func testUnavailableSharingKeepsAppliedCalendarAndOffersRetryAfterRelaunch() {
        let app = launch(joined: true)
        app.buttons["Calendar options"].tap()
        app.buttons["Finish schedule setup"].tap()
        let save = app.buttons["Save and share schedule"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()
        let today = app.buttons[dayKey(.now)]
        XCTAssertTrue(today.waitForExistence(timeout: 5))
        let retry = app.buttons["Retry sharing"]
        for index in 0..<2 {
            if index == 1 { app.terminate(); app.launchCalendar() }
            today.tap()
            XCTAssertTrue(app.staticTexts["calendar-stay-dates"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.staticTexts["Saved on this iPhone"].exists)
            XCTAssertFalse(retry.exists)
            XCTAssertTrue(dayAdjust(app).exists)
            app.buttons["calendar-day-close"].tap()
            app.buttons["Calendar options"].tap()
            XCTAssertTrue(retry.exists)
            if index == 0 { retry.tap() }
        }
        XCTAssertFalse(app.staticTexts["Awaiting co-parent approval"].exists)
    }

    func testPendingScheduleOnAnotherDeviceOpensForItsAuthorAndForReviewByTheOtherParent() {
        for sender in ["self", "other"] {
            let app = launch(pendingCustody: sender)
            let today = app.buttons[dayKey(.now)]
            XCTAssertTrue(today.waitForExistence(timeout: 8))
            XCTAssertTrue(today.label.contains("Unscheduled"), today.label)
            app.buttons["Calendar options"].tap()
            let review = app.buttons["Review requested schedule"]
            XCTAssertTrue(review.waitForExistence(timeout: 4))
            if sender == "self" {
                let edit = app.buttons["Edit schedule"]
                XCTAssertTrue(edit.exists)
                edit.tap()
                let pattern = app.buttons["schedule-pattern"]
                XCTAssertTrue(pattern.waitForExistence(timeout: 4))
                XCTAssertEqual(pattern.value as? String, "Alternating weeks")
                XCTAssertEqual(app.buttons["schedule-first-parent"].value as? String, "Jordan")
                app.buttons["schedule-handoff"].tap()
                XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '9:00' OR value CONTAINS '9:00'")).firstMatch.exists)
                app.buttons["Done"].tap()
                app.buttons["schedule-initial-pickup"].tap()
                XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '10:00' OR value CONTAINS '10:00'")).firstMatch.exists)
            } else {
                XCTAssertFalse(app.buttons["Edit schedule"].exists)
                review.tap()
                XCTAssertTrue(app.navigationBars["Schedule request"].waitForExistence(timeout: 4))
                for (label, time) in [("Recurring handoff", "9:00"), ("First-day pickup", "10:00")] {
                    let row = app.descendants(matching: .any).matching(NSPredicate(
                        format: "label BEGINSWITH %@ AND (label CONTAINS %@ OR value CONTAINS %@)", label, time, time
                    )).firstMatch
                    XCTAssertTrue(row.exists, "\(label) should announce \(time)")
                }
            }
            app.terminate()
        }
    }

    private func editorChildren(in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["event-children"].firstMatch
    }

    private func openChildrenPicker(in app: XCUIApplication) {
        let children = editorChildren(in: app)
        bringIntoView(children, in: app)
        children.tap()
        XCTAssertTrue(app.navigationBars["Children"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.keyboards.firstMatch.exists)
    }

    private func checkChild(_ name: String, selected: Bool, in app: XCUIApplication) {
        let checkbox = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'event-child-' AND label == %@", name)).firstMatch
        XCTAssertTrue(checkbox.exists, name)
        XCTAssertEqual(checkbox.isSelected, selected, name)
    }

    private func chooseCalendarChild(_ name: String, in app: XCUIApplication) {
        let picker = app.buttons["calendar-child-picker"]
        picker.tap()
        app.buttons[name].tap()
        XCTAssertEqual(picker.value as? String, name)
    }

    private func controlText(_ control: XCUIElement) -> String {
        [control.label, control.value as? String ?? ""].joined(separator: " ")
    }

    private func submitPicker(in app: XCUIApplication) {
        let swapDone = app.buttons["swap-picker-done"]
        if swapDone.exists { swapDone.tap() }
        else { app.navigationBars["Children"].buttons["Done"].tap() }
        XCTAssertFalse(app.navigationBars["Children"].exists)
    }

    func testEventFromEverettsDaySharesOneEditableEventWithAvery() throws {
        let app = launch(november: true, eventSiblings: true)
        chooseCalendarChild("Everett", in: app)
        app.openFamilySettings()
        app.buttons["Appearance"].tap()
        app.buttons["Dark"].tap()
        app.tabBars.buttons["Calendar"].tap()
        let date = app.buttons["calendar-day-2026-11-04"]
        XCTAssertTrue(date.waitForExistence(timeout: 5))
        date.tap()
        app.buttons["calendar-day-add-event"].tap()

        let title = app.textFields["Event title"]
        let save = app.buttons["Save"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled)
        XCTAssertFalse(app.buttons["More options"].exists)
        XCTAssertEqual(editorChildren(in: app).value as? String, "All children")
        capture("02a Event editor with keyboard", in: app)
        let startTime = app.buttons["event-time-Starts"]
        let endTime = app.buttons["event-time-Ends"]
        XCTAssertTrue(controlText(startTime).contains("3:00"), startTime.debugDescription)
        XCTAssertTrue(controlText(endTime).contains("4:00"), endTime.debugDescription)
        title.typeText("Library club")

        openChildrenPicker(in: app)
        checkChild("Everett", selected: true, in: app)
        checkChild("Avery", selected: true, in: app)
        checkChild("Riley", selected: true, in: app)
        XCTAssertLessThan(app.buttons["Everett"].frame.midY, app.buttons["Avery"].frame.midY)
        XCTAssertLessThan(app.buttons["Avery"].frame.midY, app.buttons["Riley"].frame.midY)
        capture("02b Children picker in dark mode", in: app)
        app.buttons["Riley"].tap()
        submitPicker(in: app)

        openChildrenPicker(in: app)
        checkChild("Everett", selected: true, in: app)
        checkChild("Avery", selected: true, in: app)
        checkChild("Riley", selected: false, in: app)
        submitPicker(in: app)
        let summary = controlText(editorChildren(in: app))
        XCTAssertTrue(summary.contains("Everett") && summary.contains("Avery"), summary)

        let location = app.textFields["event-location"]
        bringIntoView(location, in: app)
        location.tap()
        location.typeText("Oak Street Library\n")
        let responsible = app.buttons["event-responsible-adult"]
        bringIntoView(responsible, in: app)
        responsible.tap()
        app.buttons["Parent"].tap()
        app.buttons["event-adults-done"].tap()
        openChildrenPicker(in: app)
        checkChild("Riley", selected: false, in: app)
        app.buttons["Select all"].tap()
        checkChild("Riley", selected: true, in: app)
        // Pull down the picker. Only Done is allowed to change the underlying draft.
        let top = app.navigationBars["Children"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
        let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97))
        top.press(forDuration: 0.05, thenDragTo: bottom)
        XCTAssertTrue(app.navigationBars["New event"].waitForExistence(timeout: 5))
        openChildrenPicker(in: app)
        checkChild("Riley", selected: false, in: app)
        submitPicker(in: app)
        XCTAssertEqual(location.value as? String, "Oak Street Library")
        XCTAssertTrue(controlText(responsible).contains("Parent"))
        XCTAssertEqual(title.value as? String, "Library club")

        save.tap()
        let event = eventRow("Library club", in: app)
        XCTAssertTrue(event.waitForExistence(timeout: 5))
        XCTAssertTrue(event.label.contains("3:00") && event.label.contains("4:00"), event.label)
        app.buttons["calendar-day-close"].tap()
        XCTAssertEqual(app.buttons["calendar-child-picker"].value as? String, "Everett")
        XCTAssertTrue(date.isSelected)

        chooseCalendarChild("Riley", in: app)
        XCTAssertFalse(date.label.contains("Library club"))
        chooseCalendarChild("Avery", in: app)
        date.tap()
        event.tap()
        XCTAssertTrue(app.navigationBars["Edit event"].waitForExistence(timeout: 5))
        XCTAssertEqual(location.value as? String, "Oak Street Library")
        XCTAssertTrue(controlText(responsible).contains("Parent"))
        openChildrenPicker(in: app)
        checkChild("Everett", selected: true, in: app)
        checkChild("Avery", selected: true, in: app)
        checkChild("Riley", selected: false, in: app)
        app.buttons["Everett"].tap()
        app.buttons["Riley"].tap()
        submitPicker(in: app)
        title.tap()
        title.typeText(" rescheduled\n")
        save.tap()
        XCTAssertTrue(eventRow("Library club rescheduled", in: app).waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Library club'")).count, 1)
        app.buttons["calendar-day-close"].tap()
        chooseCalendarChild("Everett", in: app)
        XCTAssertFalse(date.label.contains("Library club"))
        chooseCalendarChild("Riley", in: app)
        XCTAssertTrue(date.label.contains("Library club rescheduled"))
        app.terminate()
        app.launchCalendar()
        XCTAssertEqual(app.buttons["calendar-child-picker"].value as? String, "All children")
        XCTAssertTrue(date.label.contains("Library club rescheduled"))
        chooseCalendarChild("Everett", in: app)
        XCTAssertFalse(date.label.contains("Library club"))
        chooseCalendarChild("Avery", in: app)
        XCTAssertTrue(date.label.contains("Library club rescheduled"))
    }

    private func openDateRange(in app: XCUIApplication) -> XCUIElement {
        let dates = app.buttons["event-dates"]
        bringIntoView(dates, in: app)
        dates.tap()
        XCTAssertTrue(app.navigationBars["Dates"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        let calendar = app.descendants(matching: .any)["event-range-calendar"].firstMatch
        XCTAssertTrue(calendar.waitForExistence(timeout: 5))
        return calendar
    }

    private func calendarDate(_ month: String, _ number: Int, in calendar: XCUIElement) -> XCUIElement {
        calendar.buttons.matching(NSPredicate(format: "label MATCHES[c] %@", ".*\\b\(month) \(number)\\b.*")).firstMatch
    }

    private func assertHighlighted(_ month: String, _ number: Int, _ expected: Bool, in calendar: XCUIElement,
                                   file: StaticString = #filePath, line: UInt = #line) {
        let date = calendarDate(month, number, in: calendar)
        XCTAssertTrue(date.exists, "\(month) \(number)", file: file, line: line)
        XCTAssertEqual(date.isSelected, expected, date.debugDescription, file: file, line: line)
    }

    func testPineHillClosureUsesItsSavedTitleAndAssignedChildrenThroughoutTheCalendar() throws {
        // Keep Patrick blue in the reference family while isolating each test’s storage.
        let scope = "00000000" + UUID().uuidString.dropFirst(8)
        let app = launch(scope, november: true, eventSiblings: true, siblingStay: "pine-hill")
        let picker = app.buttons["calendar-child-picker"]
        let close = app.buttons["calendar-day-close"]
        let addEvent = app.buttons["calendar-day-add-event"]
        let save = app.buttons["Save"]
        let title = app.textFields["Event title"]
        let closureName = "Pine Hill Winter Break"
        let appointment = "Family appointment"
        let band = closureBand(from: "2026-12-02", through: "2026-12-05", in: app)
        func day(_ number: Int) -> XCUIElement {
            app.buttons[String(format: "calendar-day-2026-12-%02d", number)]
        }
        // Use the real editor, on a locally writable family with no pre-existing events.
        createDecemberClosure(closureName, dates: 2...5, in: app)
        day(3).tap()
        addEvent.tap()
        title.typeText(appointment + "\n")
        XCTAssertEqual(editorChildren(in: app).value as? String, "All children")
        save.tap()
        XCTAssertTrue(eventRow(appointment, in: app).waitForExistence(timeout: 5))
        close.tap()

        // Rehydrate both saved records before checking any calendar or editor.
        app.terminate()
        app.launchCalendar()
        app.buttons["Next month"].tap()
        XCTAssertEqual(picker.value as? String, "All children")
        XCTAssertEqual(band.label, closureName)
        let affected = try XCTUnwrap(band.value as? String)
        XCTAssertTrue(affected.contains("Everett") && affected.contains("Julan") && !affected.contains("Riley"), affected)
        XCTAssertEqual(band.frame.minX, day(2).frame.minX, accuracy: 2)
        XCTAssertEqual(band.frame.maxX, day(5).frame.maxX, accuracy: 2)
        let familyLabel = try renderedLabel(band)
        XCTAssertTrue(familyLabel.contains(closureName), familyLabel)
        XCTAssertTrue(familyLabel.contains("2 of 3") || (familyLabel.contains("Everett") && familyLabel.contains("Julan")), familyLabel)
        capture("Pine Hill Winter Break – All children", in: app)

        day(3).tap()
        let row = eventRow(closureName, in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("All day · Everett and Julan"), row.label)
        let time = eventRow(appointment, in: app).label
        XCTAssertTrue(time.contains("3:00") && time.contains("4:00") && time.contains("All children"), time)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-event-'")).count, 2)
        let appointmentRow = eventRow(appointment, in: app)
        var previousRowY: CGFloat?
        let twoVisibleRows = expectation(for: NSPredicate { _, _ in
            let currentY = row.frame.midY
            defer { previousRowY = currentY }
            return previousRowY.map { abs($0 - currentY) < 0.5 } == true &&
                appointmentRow.frame.maxY <= addEvent.frame.minY + 2
        }, evaluatedWith: app)
        wait(for: [twoVisibleRows], timeout: 5)
        capture("Pine Hill Winter Break – December 3 Day details", in: app)
        let originalPosition = row.frame.midY
        let dayTitle = app.staticTexts["calendar-day-title"]
        let originalHeader = dayTitle.frame.midY
        row.tap()
        XCTAssertTrue(app.navigationBars["Edit event"].waitForExistence(timeout: 5))
        XCTAssertEqual(title.value as? String, closureName)
        let range = try XCTUnwrap(app.buttons["event-dates"].value as? String)
        XCTAssertTrue(["Dec", "2", "5", "2026"].allSatisfy(range.contains), range)
        openChildrenPicker(in: app)
        checkChild("Everett", selected: true, in: app)
        checkChild("Julan", selected: true, in: app)
        checkChild("Riley", selected: false, in: app)
        submitPicker(in: app)
        app.buttons["calendar-event-back"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        let restoredPosition = expectation(for: NSPredicate { _, _ in
            abs(row.frame.midY - originalPosition) <= 3
        }, evaluatedWith: row)
        XCTAssertEqual(XCTWaiter.wait(for: [restoredPosition], timeout: 5), .completed,
                       "Back should restore the measured sheet position. Row: \(originalPosition) → \(row.frame.midY). Header: \(originalHeader) → \(dayTitle.frame.midY).")
        XCTAssertTrue(day(3).isSelected)
        XCTAssertEqual(picker.value as? String, "All children")
        close.tap()

        var weekHeightWithClosure: CGFloat = 0
        for name in ["Everett", "Julan", "Riley"] {
            chooseCalendarChild(name, in: app)
            let included = name != "Riley"
            XCTAssertEqual(band.exists, included, name)
            let weekHeight = day(10).frame.minY - day(3).frame.minY
            if included {
                XCTAssertEqual(band.label, closureName)
                XCTAssertEqual(try renderedLabel(band), closureName)
                weekHeightWithClosure = weekHeight
            } else {
                XCTAssertLessThan(weekHeight, weekHeightWithClosure - 10, "Riley’s week should reclaim the closure band height")
            }
            for number in 1...6 {
                let label = day(number).label
                XCTAssertEqual(label.contains(closureName), included && (2...5).contains(number), label)
                XCTAssertEqual(label.contains(appointment), number == 3, label)
            }
            // The event dot is the bottommost ink in each child's Dec 3 cell.
            let ink: (Int, Int, Int) -> Bool = { r, g, b in max(r, g, b) < 65 }
            let marked = try pixelBounds(in: day(3), matching: ink)
            let ordinary = try pixelBounds(in: day(2), matching: ink)
            XCTAssertGreaterThan(marked.maxY, ordinary.maxY + 2, name)
            day(3).tap()
            XCTAssertEqual(eventRow(closureName, in: app).exists, included)
            XCTAssertTrue(eventRow(appointment, in: app).exists)
            if name == "Julan" {
                row.tap()
                app.buttons["calendar-event-close"].tap()
                XCTAssertFalse(close.exists)
                XCTAssertTrue(day(3).isSelected)
                XCTAssertEqual(picker.value as? String, "Julan")
            } else {
                close.tap()
            }
        }
    }

    func testAllDaySchoolBreakSpansFiveInclusiveDatesForAllSelectedChildren() {
        let app = launch(november: true, eventSiblings: true)
        app.buttons["calendar-day-2026-11-23"].tap()
        app.buttons["calendar-day-add-event"].tap()
        let title = app.textFields["Event title"]
        title.typeText("Thanksgiving Break")
        let allDay = app.switches["All day"].firstMatch
        allDay.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(allDay.value as? String, "1")
        for field in ["event-time-Starts", "event-time-Ends", "event-date-Starts", "event-date-Ends"] {
            XCTAssertFalse(app.buttons[field].exists)
        }
        XCTAssertFalse(app.buttons["More options"].exists)
        let closure = app.switches["School closure"].firstMatch
        bringIntoView(closure, in: app)
        closure.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(closure.value as? String, "1")

        let dates = app.buttons["event-dates"]
        let calendar = openDateRange(in: app)
        let ends = app.buttons["event-range-end"]
        let done = app.buttons["event-range-done"]
        assertHighlighted("November", 23, true, in: calendar)
        calendarDate("November", 23, in: calendar).tap()
        XCTAssertTrue(ends.isSelected)
        XCTAssertTrue(done.isEnabled)
        calendarDate("November", 27, in: calendar).tap()
        XCTAssertEqual(app.staticTexts["event-range-count"].label, "5 days")
        for number in 22...28 {
            assertHighlighted("November", number, (23...27).contains(number), in: calendar)
        }
        capture("Native calendar selecting November 23–27", in: app)
        done.tap()
        let displayedRange = dates.value as? String ?? ""
        XCTAssertTrue(["Nov", "23", "27", "2026"].allSatisfy(displayedRange.contains), displayedRange)
        XCTAssertEqual(title.value as? String, "Thanksgiving Break")
        XCTAssertEqual(closure.value as? String, "1")
        openChildrenPicker(in: app)
        for name in ["Everett", "Avery", "Riley"] { app.buttons[name].tap() }
        submitPicker(in: app)
        XCTAssertFalse(app.buttons["Save"].isEnabled)
        XCTAssertTrue(controlText(editorChildren(in: app)).contains("Select children"))
        openChildrenPicker(in: app)
        app.buttons["Select all"].tap()
        for name in ["Everett", "Avery", "Riley"] { checkChild(name, selected: true, in: app) }
        submitPicker(in: app)
        XCTAssertTrue(controlText(editorChildren(in: app)).contains("All children"))
        app.buttons["Save"].tap()
        let holiday = eventRow("Thanksgiving Break", in: app)
        XCTAssertTrue(holiday.waitForExistence(timeout: 5))
        holiday.tap()
        XCTAssertTrue(app.navigationBars["Edit event"].waitForExistence(timeout: 5))
        XCTAssertEqual(allDay.value as? String, "1")
        XCTAssertEqual(dates.value as? String, displayedRange)
        capture("Thanksgiving Break reopened in Edit event", in: app)
        let reopened = openDateRange(in: app)
        for number in 22...28 {
            assertHighlighted("November", number, (23...27).contains(number), in: reopened)
        }
        app.navigationBars["Dates"].buttons["Cancel"].tap()
        app.buttons["calendar-event-back"].tap()
        XCTAssertTrue(holiday.waitForExistence(timeout: 5))
        app.buttons["calendar-day-close"].tap()
        for name in ["Everett", "Avery", "Riley"] {
            chooseCalendarChild(name, in: app)
            for number in 22...28 {
                let day = app.buttons["calendar-day-2026-11-\(number)"]
                XCTAssertEqual(day.label.contains("Thanksgiving Break"), (23...27).contains(number), day.label)
            }
            let range = closureBand(from: "2026-11-23", through: "2026-11-27", in: app)
            XCTAssertEqual(range.label, "Thanksgiving Break")
            if name == "Everett" { capture("Thanksgiving Break on Everett’s calendar", in: app) }
        }
    }

    private func timeValue(_ button: XCUIElement) -> String {
        (button.value as? String ?? "").split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    private func setWheelTime(hour: String, period: String, in app: XCUIApplication) {
        let wheels = app.pickerWheels
        XCTAssertTrue(wheels.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(wheels.count, 3, "These English-language reference captures use a 12-hour clock.")
        let hourWheel = wheels.element(boundBy: 0)
        let minuteWheel = wheels.element(boundBy: 1)
        let periodWheel = wheels.element(boundBy: 2)
        if hourWheel.value as? String != hour { hourWheel.adjust(toPickerWheelValue: hour) }
        if minuteWheel.value as? String != "00" { minuteWheel.adjust(toPickerWheelValue: "00") }
        if periodWheel.value as? String != period { periodWheel.adjust(toPickerWheelValue: period) }
    }

    func testTimedEventEndpointSheetsPreserveStagedTimesAndReopenOneSavedEvent() {
        continueAfterFailure = false
        let app = launchNovemberToday(now: "2026-11-27T17:40:00Z", fixture: "event-dates")
        let event = eventRow("Thanksgiving Break", in: app)
        let allDay = app.switches["All day"].firstMatch
        let startDate = app.buttons["event-date-Starts"]
        let endDate = app.buttons["event-date-Ends"]
        let startTime = app.buttons["event-time-Starts"]
        let endTime = app.buttons["event-time-Ends"]
        let calendar = app.descendants(matching: .any)["event-range-calendar"].firstMatch
        let dateNavigation = app.navigationBars["Dates"]
        let count = app.staticTexts["event-range-count"]
        let timedError = app.staticTexts["event-interval-error"]
        let save = app.buttons["calendar-event-save"]
        let timeDone = app.buttons["event-time-done"]
        let toggle = allDay.coordinate(withNormalizedOffset: .init(dx: 0.93, dy: 0.5))

        func day(_ number: Int) -> XCUIElement { app.buttons["calendar-day-2026-11-\(number)"] }
        func screenshot(_ name: String) {
            let image = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
            image.name = name
            image.lifetime = .keepAlways
            add(image)
        }
        day(27).tap()
        event.tap()
        toggle.tap()
        XCTAssertEqual(startDate.value as? String, "Nov 23, 2026")
        XCTAssertEqual(endDate.value as? String, "Nov 27, 2026")
        startTime.tap()
        XCTAssertTrue(app.navigationBars["Start time"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["event-time-context"].label, "Monday, November 23")
        setWheelTime(hour: "3", period: "PM", in: app)
        timeDone.tap()
        endTime.tap()
        setWheelTime(hour: "4", period: "PM", in: app)
        timeDone.tap()
        XCTAssertEqual(timeValue(startTime), "3:00 PM")
        XCTAssertEqual(timeValue(endTime), "4:00 PM")
        screenshot("01-timed-editor")

        startDate.tap()
        XCTAssertTrue(app.buttons["event-range-start"].isSelected)
        XCTAssertEqual(count.label, "5 calendar dates")
        XCTAssertTrue(calendarDate("November", 23, in: calendar).isSelected)
        XCTAssertTrue(calendarDate("November", 27, in: calendar).isSelected)
        screenshot("02-custody-dates")
        calendarDate("November", 24, in: calendar).tap()
        dateNavigation.buttons["Cancel"].tap()
        XCTAssertEqual(startDate.value as? String, "Nov 23, 2026")

        endDate.tap()
        XCTAssertTrue(app.buttons["event-range-end"].isSelected)
        calendarDate("November", 22, in: calendar).tap()
        XCTAssertTrue(app.staticTexts["event-range-error"].exists)
        XCTAssertEqual(count.label, "5 calendar dates")
        calendarDate("November", 26, in: calendar).tap()
        XCTAssertEqual(count.label, "4 calendar dates")
        app.buttons["event-range-done"].tap()
        XCTAssertEqual(timeValue(startTime), "3:00 PM")
        XCTAssertEqual(timeValue(endTime), "4:00 PM")
        endTime.tap()
        let endNavigation = app.navigationBars["End time"]
        XCTAssertTrue(endNavigation.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["event-time-context"].label, "Thursday, November 26")
        screenshot("03-time-picker")
        setWheelTime(hour: "6", period: "AM", in: app)
        endNavigation.buttons["Cancel"].tap()
        XCTAssertEqual(timeValue(endTime), "4:00 PM")
        startTime.tap()
        setWheelTime(hour: "1", period: "PM", in: app)
        app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.2)).tap()
        XCTAssertEqual(timeValue(startTime), "3:00 PM")

        endDate.tap()
        calendarDate("November", 23, in: calendar).tap()
        XCTAssertEqual(count.label, "1 calendar date")
        app.buttons["event-range-done"].tap()
        endTime.tap()
        setWheelTime(hour: "3", period: "PM", in: app)
        timeDone.tap()
        XCTAssertEqual(timedError.label, "The event must end after it starts.")
        XCTAssertFalse(save.isEnabled)
        for button in [startDate, startTime, endDate, endTime] { XCTAssertTrue(button.isEnabled) }
        screenshot("04-validation")

        toggle.tap()
        XCTAssertTrue(save.isEnabled)
        _ = openDateRange(in: app)
        calendarDate("November", 26, in: calendar).tap()
        XCTAssertEqual(count.label, "4 days")
        app.buttons["event-range-done"].tap()
        toggle.tap()
        XCTAssertEqual(startDate.value as? String, "Nov 23, 2026")
        XCTAssertEqual(endDate.value as? String, "Nov 26, 2026")
        XCTAssertEqual(timeValue(startTime), "3:00 PM")
        XCTAssertEqual(timeValue(endTime), "3:00 PM")
        XCTAssertTrue(save.isEnabled)
        startDate.tap()
        calendarDate("November", 30, in: calendar).tap()
        XCTAssertEqual(count.label, "1 calendar date")
        app.buttons["event-range-done"].tap()
        XCTAssertEqual(endDate.value as? String, "Nov 30, 2026")
        XCTAssertEqual(timedError.label, "The event must end after it starts.")
        XCTAssertFalse(save.isEnabled)
        endDate.tap()
        calendar.buttons["Next month"].tap()
        calendarDate("December", 2, in: calendar).tap()
        XCTAssertEqual(count.label, "3 calendar dates")
        app.buttons["event-range-done"].tap()
        XCTAssertTrue(save.isEnabled)
        save.tap()

        app.terminate()
        app.launchCalendar()
        day(30).tap()
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Thanksgiving Break'")).count, 1)
        event.tap()
        XCTAssertEqual(startDate.value as? String, "Nov 30, 2026")
        XCTAssertEqual(endDate.value as? String, "Dec 2, 2026")
        XCTAssertEqual(timeValue(startTime), "3:00 PM")
        XCTAssertEqual(timeValue(endTime), "3:00 PM")
        XCTAssertEqual(editorChildren(in: app).value as? String, "All children")
        endDate.tap()
        XCTAssertTrue(calendar.staticTexts["December 2026"].exists)
        XCTAssertTrue(app.buttons["event-range-end"].isSelected)
        dateNavigation.buttons["Cancel"].tap()
        startDate.tap()
        XCTAssertTrue(calendar.staticTexts["November 2026"].exists)
        XCTAssertTrue(app.buttons["event-range-start"].isSelected)
    }

    func testTimedEventHonorsTwentyFourHourPreferenceInEditorAndWheel() {
        continueAfterFailure = false
        let app = launchNovemberToday(now: "2026-11-27T17:40:00Z", fixture: "event-dates", localeIdentifier: "en_US@hours=h23")
        app.buttons["calendar-day-2026-11-23"].tap()
        app.buttons["calendar-day-add-event"].tap()
        let starts = app.buttons["event-time-Starts"]
        let ends = app.buttons["event-time-Ends"]
        let startLabel = timeValue(starts)
        let endLabel = timeValue(ends)
        starts.tap()
        let wheels = app.pickerWheels
        XCTAssertTrue(wheels.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(wheels.count, 2, "Editor shows " + startLabel + " and " + endLabel + ". " + wheels.debugDescription)
        XCTAssertEqual(startLabel, "15:00")
        XCTAssertEqual(endLabel, "16:00")
        wheels.element(boundBy: 0).adjust(toPickerWheelValue: "22")
        app.buttons["event-time-done"].tap()
        XCTAssertEqual(timeValue(starts), "22:00")
        XCTAssertEqual(timeValue(ends), "16:00")
    }

    func testNewTimedOvernightEventEndsExclusivelyAtMidnight() {
        continueAfterFailure = false
        let app = launchNovemberToday(now: "2026-11-27T17:40:00Z", fixture: "event-dates")
        let title = "Overnight visit"
        let event = eventRow(title, in: app)
        let first = app.buttons["calendar-day-2026-11-23"]
        let second = app.buttons["calendar-day-2026-11-24"]
        let close = app.buttons["calendar-day-close"]
        let startClock = app.buttons["event-time-Starts"]
        let endClock = app.buttons["event-time-Ends"]
        let done = app.buttons["event-time-done"]
        let save = app.buttons["Save"]
        first.tap()
        app.buttons["calendar-day-add-event"].tap()
        app.textFields["Event title"].typeText(title + "\n")
        XCTAssertEqual(timeValue(startClock), "3:00 PM")
        XCTAssertEqual(timeValue(endClock), "4:00 PM")
        startClock.tap()
        setWheelTime(hour: "10", period: "PM", in: app)
        done.tap()
        XCTAssertFalse(save.isEnabled)
        app.buttons["event-date-Ends"].tap()
        app.buttons["event-range-day-2026-11-24"].tap()
        app.buttons["event-range-done"].tap()
        endClock.tap()
        setWheelTime(hour: "7", period: "AM", in: app)
        done.tap()
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(event.waitForExistence(timeout: 5))
        close.tap()
        second.tap()
        event.tap()
        XCTAssertEqual(timeValue(startClock), "10:00 PM")
        XCTAssertEqual(timeValue(endClock), "7:00 AM")
        endClock.tap()
        setWheelTime(hour: "12", period: "AM", in: app)
        done.tap()
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertFalse(event.exists)
        close.tap()
        XCTAssertFalse(second.label.contains(title))
        XCTAssertTrue(first.label.contains(title))
        first.tap()
        event.tap()
        XCTAssertEqual(app.buttons["event-date-Ends"].value as? String, "Nov 24, 2026")
        XCTAssertEqual(timeValue(startClock), "10:00 PM")
        XCTAssertEqual(timeValue(endClock), "12:00 AM")
    }

    func testThanksgivingDateEndpointsPersistAndUpdateCalendarCoverage() throws {
        continueAfterFailure = false
        let app = launchNovemberToday(now: "2026-11-27T17:29:00Z", fixture: "event-dates")
        let close = app.buttons["calendar-day-close"]
        let title = "Thanksgiving Break"
        let event = eventRow(title, in: app)
        let starts = app.buttons["event-range-start"]
        let ends = app.buttons["event-range-end"]
        let count = app.staticTexts["event-range-count"]
        func day(_ number: Int) -> XCUIElement { app.buttons["calendar-day-2026-11-\(number)"] }
        func screenshot(_ name: String) {
            let image = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
            image.name = name
            image.lifetime = .keepAlways
            add(image)
        }
        XCTAssertTrue(day(27).waitForExistence(timeout: 6))
        let original = closureBand(from: "2026-11-23", through: "2026-11-27", in: app)
        XCTAssertEqual(original.label, title)
        let custody = (22...28).map { day($0).label.components(separatedBy: ", " + title)[0] }
        day(27).tap()
        event.tap()
        XCTAssertTrue(app.navigationBars["Edit event"].waitForExistence(timeout: 5))
        let calendar = openDateRange(in: app)
        XCTAssertEqual(starts.value as? String, "Nov 23")
        XCTAssertEqual(ends.value as? String, "Nov 27")
        XCTAssertTrue(ends.isSelected)
        XCTAssertEqual(count.label, "5 days")
        for d in 22...28 { assertHighlighted("November", d, (23...27).contains(d), in: calendar) }
        screenshot("01-existing-range")
        calendarDate("November", 26, in: calendar).tap()
        XCTAssertEqual(ends.value as? String, "Nov 26")
        XCTAssertEqual(count.label, "4 days")
        for d in 22...28 { assertHighlighted("November", d, (23...26).contains(d), in: calendar) }
        XCTAssertTrue(calendarDate("November", 27, in: calendar).label.contains("Today"))
        screenshot("02-shortened-range")
        app.buttons["event-range-done"].tap()
        XCTAssertEqual(app.buttons["event-dates"].value as? String, "Nov 23–26, 2026")
        screenshot("03-editor-summary")
        app.buttons["calendar-event-save"].tap()
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertFalse(event.exists)
        close.tap()
        let revised = closureBand(from: "2026-11-23", through: "2026-11-26", in: app)
        XCTAssertTrue(revised.waitForExistence(timeout: 5))
        XCTAssertFalse(original.exists)
        XCTAssertEqual(revised.label, title)
        XCTAssertEqual(revised.frame.minX, day(23).frame.minX, accuracy: 1)
        XCTAssertEqual(revised.frame.maxX, day(26).frame.maxX, accuracy: 1)
        screenshot("04-saved-calendar")
        app.terminate()
        app.launchCalendar()
        XCTAssertTrue(revised.waitForExistence(timeout: 5))
        for d in 22...28 {
            let label = day(d).label
            XCTAssertEqual(label.contains(title), (23...26).contains(d), label)
            XCTAssertEqual(label.components(separatedBy: ", " + title)[0], custody[d - 22])
            day(d).tap()
            XCTAssertEqual(event.exists, (23...26).contains(d))
            close.tap()
        }
        day(25).tap()
        event.tap()
        _ = openDateRange(in: app)
        XCTAssertEqual(starts.value as? String, "Nov 23")
        XCTAssertEqual(ends.value as? String, "Nov 26")
        XCTAssertTrue(ends.isSelected)
        XCTAssertEqual(count.label, "4 days")

        calendar.buttons["Next month"].tap()
        calendarDate("December", 1, in: calendar).tap()
        app.buttons["event-range-done"].tap()
        app.buttons["calendar-event-save"].tap()
        XCTAssertTrue(event.waitForExistence(timeout: 5))
        event.tap()
        _ = openDateRange(in: app)
        XCTAssertTrue(ends.isSelected)
        XCTAssertEqual(ends.value as? String, "Dec 1")
        XCTAssertTrue(calendar.staticTexts["December 2026"].exists)
        XCTAssertEqual(count.label, "9 days")
    }

    func testJanuaryDatePickerDismissalsUpdateOnlyTheEventDraftUntilSave() {
        continueAfterFailure = false
        let app = launch(eventSiblings: true, calendarNow: "2028-01-01T18:00:00Z")
        let title = "January family visit"
        let newEvent = app.navigationBars["New event"]
        let dates = app.buttons["event-dates"]
        let done = app.buttons["event-range-done"]
        let cancel = app.buttons["event-picker-cancel"]
        let save = app.buttons["calendar-event-save"]
        let first = app.buttons["calendar-day-2028-01-01"]
        let seventh = app.buttons["calendar-day-2028-01-07"]
        let eighth = app.buttons["calendar-day-2028-01-08"]
        let closeDay = app.buttons["calendar-day-close"]
        let event = eventRow(title, in: app)

        for dismissal in ["Done", "Outside", "Swipe"] {
            app.buttons["Add event"].tap()
            let field = app.textFields["Event title"]
            field.tap()
            field.typeText(title + "\n")
            app.switches["All day"].firstMatch.coordinate(withNormalizedOffset: .init(dx: 0.93, dy: 0.5)).tap()
            let calendar = openDateRange(in: app)
            calendarDate("January", 1, in: calendar).tap()
            calendarDate("January", 7, in: calendar).tap()
            XCTAssertEqual(app.staticTexts["event-range-count"].label, "7 days")
            XCTAssertTrue(done.isHittable)
            XCTAssertFalse(save.exists)
            let header = app.navigationBars["Dates"]
            switch dismissal {
            case "Done":
                done.tap()
            case "Outside":
                header.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0))
                    .withOffset(.init(dx: 0, dy: -32)).tap()
            default:
                let grip = header.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0))
                grip.press(forDuration: 0.1, thenDragTo: grip.withOffset(.init(dx: 0, dy: 16)))
                XCTAssertTrue(done.isHittable, "A short drag should leave Dates open.")
                grip.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.97)))
            }
            XCTAssertTrue(newEvent.waitForExistence(timeout: 5), dismissal)
            XCTAssertEqual(dates.value as? String, "Jan 1–7, 2028", dismissal)
            _ = openDateRange(in: app)
            XCTAssertEqual(app.buttons["event-range-start"].value as? String, "Jan 1")
            XCTAssertEqual(app.buttons["event-range-end"].value as? String, "Jan 7")
            XCTAssertEqual(app.staticTexts["event-range-count"].label, "7 days")
            app.buttons["event-range-end"].tap()
            calendarDate("January", 8, in: calendar).tap()
            cancel.tap()
            XCTAssertEqual(dates.value as? String, "Jan 1–7, 2028")
            if dismissal == "Swipe" {
                save.tap()
            } else {
                newEvent.buttons["Cancel"].tap()
                first.tap()
                XCTAssertFalse(event.exists, "Cancel in the editor must discard the event.")
                closeDay.tap()
            }
        }

        app.terminate()
        app.launchCalendar()
        for day in [first, seventh] {
            day.tap()
            XCTAssertTrue(event.waitForExistence(timeout: 5), day.label)
            closeDay.tap()
        }
        eighth.tap()
        XCTAssertFalse(event.exists)
    }

    func testAllDayEndpointsAcrossMonthsAndYearsApplyCompletedDismissals() {
        continueAfterFailure = false
        let app = launch(november: true, eventSiblings: true)
        app.buttons["calendar-day-2026-11-23"].tap()
        app.buttons["calendar-day-add-event"].tap()
        let title = app.textFields["Event title"]
        title.typeText("Family visit\n")
        let allDay = app.switches["All day"].firstMatch
        allDay.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        openChildrenPicker(in: app)
        app.buttons["Riley"].tap()
        submitPicker(in: app)
        let dates = app.buttons["event-dates"]
        let calendar = openDateRange(in: app)
        let nav = app.navigationBars["Dates"]
        let starts = app.buttons["event-range-start"]
        let ends = app.buttons["event-range-end"]
        let count = app.staticTexts["event-range-count"]
        let error = app.staticTexts["event-range-error"]
        let next = calendar.buttons["Next month"]
        XCTAssertTrue(starts.isSelected)
        XCTAssertEqual(starts.value as? String, "Nov 23")
        XCTAssertEqual(ends.value as? String, "Nov 23")
        XCTAssertEqual(count.label, "1 day")
        calendarDate("November", 30, in: calendar).tap()
        XCTAssertTrue(ends.isSelected)
        XCTAssertEqual(ends.value as? String, "Nov 30")
        next.tap()
        XCTAssertEqual(count.label, "1 day")
        calendarDate("December", 2, in: calendar).tap()
        XCTAssertEqual(count.label, "3 days")
        for d in 1...3 { assertHighlighted("December", d, d <= 2, in: calendar) }
        calendar.buttons["Previous month"].tap()
        assertHighlighted("November", 30, true, in: calendar)
        calendarDate("November", 29, in: calendar).tap()
        XCTAssertTrue(error.exists)
        XCTAssertTrue(error.label.hasPrefix("Select an end date on or after ") && error.label.contains("30"), error.label)
        XCTAssertEqual(ends.value as? String, "Dec 2")
        XCTAssertEqual(count.label, "3 days")
        ends.tap()
        XCTAssertTrue(calendar.staticTexts["December 2026"].exists)
        starts.tap()
        XCTAssertTrue(calendar.staticTexts["November 2026"].exists)
        app.buttons["event-range-done"].tap()
        let crossMonth = dates.value as? String ?? ""
        XCTAssertTrue(["Nov", "30", "Dec", "2", "2026"].allSatisfy(crossMonth.contains), crossMonth)
        _ = openDateRange(in: app)
        ends.tap()
        calendarDate("December", 3, in: calendar).tap()
        XCTAssertEqual(count.label, "4 days")
        nav.buttons["Cancel"].tap()
        XCTAssertEqual(dates.value as? String, crossMonth)

        _ = openDateRange(in: app)
        starts.tap()
        next.tap()
        calendarDate("December", 31, in: calendar).tap()
        XCTAssertTrue(ends.isSelected)
        XCTAssertEqual(count.label, "1 day")
        next.tap()
        XCTAssertTrue(calendar.staticTexts["January 2027"].exists)
        calendarDate("January", 2, in: calendar).tap()
        XCTAssertEqual(count.label, "3 days")
        for d in 1...3 { assertHighlighted("January", d, d <= 2, in: calendar) }
        app.buttons["event-range-done"].tap()
        let crossYear = dates.value as? String ?? ""
        XCTAssertTrue(["Dec", "31", "Jan", "2", "2026", "2027"].allSatisfy(crossYear.contains), crossYear)

        _ = openDateRange(in: app)
        starts.tap()
        next.tap()
        calendarDate("January", 4, in: calendar).tap()
        XCTAssertEqual(ends.value as? String, "Jan 4")
        XCTAssertEqual(count.label, "1 day")
        app.buttons["event-range-done"].tap()
        let oneDay = dates.value as? String ?? ""
        XCTAssertTrue(["Jan", "4", "2027"].allSatisfy(oneDay.contains), oneDay)
        XCTAssertFalse(oneDay.contains("–"))
        _ = openDateRange(in: app)
        ends.tap()
        calendarDate("January", 7, in: calendar).tap()
        let grip = nav.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
        grip.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)))
        XCTAssertTrue(app.navigationBars["New event"].waitForExistence(timeout: 5))
        XCTAssertEqual(dates.value as? String, "Jan 4–7, 2027")
        _ = openDateRange(in: app)
        ends.tap()
        calendarDate("January", 8, in: calendar).tap()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
        XCTAssertTrue(app.navigationBars["New event"].waitForExistence(timeout: 5))
        XCTAssertEqual(dates.value as? String, "Jan 4–8, 2027")
        XCTAssertEqual(title.value as? String, "Family visit")
        XCTAssertEqual(editorChildren(in: app).value as? String, "Everett, Avery")
        allDay.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertFalse(dates.exists)
        for field in ["event-time-Starts", "event-time-Ends", "event-date-Starts", "event-date-Ends"] {
            XCTAssertTrue(app.buttons[field].exists, field)
        }
    }

    func testSingleChildEventUsesTodayAndLeavesBrowsedMonthSelected() {
        let app = launch()
        app.buttons["Previous month"].tap()
        let month = Calendar.current.date(byAdding: .month, value: -1, to: Date.now)!
        let heading = app.staticTexts[month.formatted(.dateTime.month(.wide).year())]
        XCTAssertTrue(heading.exists)
        app.buttons["Add event"].tap()
        let children = editorChildren(in: app)
        XCTAssertTrue(children.waitForExistence(timeout: 5))
        XCTAssertTrue(controlText(children).contains("Sam"), controlText(children))
        let title = app.textFields["Event title"]
        title.typeText("   ")
        XCTAssertFalse(app.buttons["Save"].isEnabled)
        title.typeText("After school reading")
        XCTAssertTrue(app.buttons["Save"].isEnabled)
        app.buttons["Save"].tap()
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        app.buttons["Next month"].tap()
        XCTAssertTrue(app.buttons[dayKey(.now)].label.contains("After school reading"))
    }

    func testCreateEditAndRemoveFamilyEventFromFilteredCalendarToday() throws {
        let app = launch()
        let tabs = app.tabBars
        app.openFamilySettings()
        app.buttons["Children"].tap()
        app.buttons["Add another child"].tap()
        let first = app.textFields["child-first-name"]
        first.tap()
        first.typeText("Avery\n")
        app.typeText("Rivera\n")
        app.buttons["Add child"].tap()
        XCTAssertTrue(app.staticTexts["Avery"].waitForExistence(timeout: 5))
        tabs.buttons["Calendar"].tap()
        let children = app.buttons["calendar-child-picker"]
        children.tap()
        app.buttons["Avery"].tap()
        // Browse away from today; the toolbar action must still use today's date.
        app.buttons["Previous month"].tap()
        app.buttons["Add event"].tap()
        let title = app.textFields["Event title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Save"].isEnabled)
        title.typeText("School conference\n")
        let finalField = app.buttons["event-responsible-adult"]
        let save = app.buttons["calendar-event-save"]
        XCTAssertTrue(finalField.isHittable && save.isHittable)
        let saveFill = try pixelBounds(in: save) { r, g, b in max(r, g, b) - min(r, g, b) > 40 }
        let gap = save.frame.minY + saveFill.minY - finalField.frame.maxY
        XCTAssertEqual(gap, 15, accuracy: 2)
        openChildrenPicker(in: app)
        checkChild("Sam", selected: true, in: app)
        checkChild("Avery", selected: true, in: app)
        submitPicker(in: app)
        app.buttons["Save"].tap()
        XCTAssertEqual(children.value as? String, "Avery")
        app.buttons["Next month"].tap()
        let today = app.buttons[dayKey(.now)]
        XCTAssertTrue(today.label.contains("School conference"), today.label)
        children.tap()
        app.buttons["Sam"].tap()
        XCTAssertTrue(today.label.contains("School conference"))
        children.tap()
        app.buttons["Avery"].tap()
        today.tap()
        let event = eventRow("School conference", in: app)
        XCTAssertTrue(event.waitForExistence(timeout: 5))
        event.tap()
        XCTAssertTrue(app.navigationBars["Edit event"].waitForExistence(timeout: 5))
        title.tap()
        title.typeText(" today")
        app.buttons["Save"].tap()
        let renamed = eventRow("School conference today", in: app)
        XCTAssertTrue(renamed.waitForExistence(timeout: 5))
        renamed.tap()
        app.buttons["More options"].tap()
        app.buttons["Delete event"].tap()
        app.buttons.matching(identifier: "Delete event").allElementsBoundByIndex.last?.tap()
        XCTAssertTrue(app.staticTexts["No events scheduled"].waitForExistence(timeout: 5))
        app.buttons["calendar-day-close"].tap()
        XCTAssertFalse(today.label.contains("School conference"))

        let startOfMonth = try XCTUnwrap(Calendar.current.dateInterval(of: .month, for: Date.now)?.start)
        let lastDayOfPriorMonth = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -1, to: startOfMonth))
        app.buttons["Previous month"].tap()
        let priorDay = app.buttons[dayKey(lastDayOfPriorMonth)]
        priorDay.tap()
        app.buttons["calendar-day-add-event"].tap()
        XCTAssertTrue(app.navigationBars["New event"].waitForExistence(timeout: 5))
        title.tap()
        title.typeText("Library visit")
        app.buttons["Save"].tap()
        XCTAssertTrue(eventRow("Library visit", in: app).waitForExistence(timeout: 5))
        app.buttons["calendar-day-close"].tap()
        XCTAssertTrue(priorDay.label.contains("Library visit"))
        children.tap()
        app.buttons["Sam"].tap()
        XCTAssertTrue(priorDay.label.contains("Library visit"))
    }
}

extension CalendarFlowTests {
    func testThanksgivingDayRowSavesAndCancelsOnSameChildAndDate() throws {
        let app = launch(november: true, eventSiblings: true)
        chooseCalendarChild("Everett", in: app)
        app.openFamilySettings()
        app.buttons["Appearance"].tap()
        app.buttons["Dark"].tap()
        app.tabBars.buttons["Calendar"].tap()
        let day = app.buttons["calendar-day-2026-11-26"]
        let child = app.buttons["calendar-child-picker"]
        XCTAssertTrue(day.waitForExistence(timeout: 5))
        day.tap()
        app.buttons["Finish schedule setup"].tap()

        // Set up the reference stay through the ordinary calendar flow.
        nameLocalParent(in: app)
        let calendar = Calendar.current
        let anchor = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 25)))
        if !calendar.isDate(.now, inSameDayAs: anchor) {
            app.buttons["schedule-start-date"].tap()
            let from = try XCTUnwrap(calendar.dateInterval(of: .month, for: .now)?.start)
            let to = try XCTUnwrap(calendar.dateInterval(of: .month, for: anchor)?.start)
            let months = try XCTUnwrap(calendar.dateComponents([.month], from: from, to: to).month)
            let direction = months < 0 ? -1 : 1
            for offset in 0..<abs(months) {
                app.buttons[direction < 0 ? "Previous month" : "Next month"].tap()
                let visible = try XCTUnwrap(calendar.date(byAdding: .month, value: (offset + 1) * direction, to: from))
                XCTAssertTrue(app.staticTexts[visible.formatted(.dateTime.month(.wide).year())].waitForExistence(timeout: 3))
            }
            let anchorDay = app.buttons["schedule-start-day-2026-11-25"]
            anchorDay.tap()
            app.buttons["Done"].tap()
        }
        app.buttons["Save schedule"].tap()
        XCTAssertTrue(day.waitForExistence(timeout: 5))
        day.tap()
        let caregiver = app.descendants(matching: .any)["custody-key-self"].firstMatch.label.replacingOccurrences(of: "Calendar key, ", with: "")
        XCTAssertTrue(stayHeading(caregiver, children: ["Everett"], in: app).exists)
        let add = app.buttons["calendar-day-add-event"]
        add.tap()
        let title = app.textFields["Event title"]
        title.typeText("Thanksgiving\n")
        app.switches["All day"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        app.switches["School closure"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        app.buttons["calendar-event-save"].tap()

        let row = eventRow("Thanksgiving", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertLessThanOrEqual(add.frame.maxY, row.frame.minY, "The open Day sheet should grow when its first event is saved.")
        app.buttons["calendar-day-close"].tap()
        day.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("All day") && row.label.contains("Edit event"), row.label)
        XCTAssertFalse(row.label.contains("School closed"), row.label)
        XCTAssertTrue(row.isHittable)
        XCTAssertLessThanOrEqual(add.frame.maxY, row.frame.minY)
        let eventID = row.identifier
        capture("Thanksgiving on November 26 in Day details", in: app)
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()

        let editor = app.navigationBars["Edit event"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(title.value as? String, "Thanksgiving")
        let dateLabel = app.buttons["event-dates"].value as? String ?? ""
        XCTAssertTrue(dateLabel.contains("Nov 26") && dateLabel.contains("2026") && !dateLabel.contains("–"), dateLabel)
        let options = app.buttons["More options"]
        let category = app.buttons["event-category"]
        let weekly = app.switches["Repeat weekly"].firstMatch
        let export = app.buttons["Add to device calendar"]
        let delete = app.buttons["Delete event"]
        XCTAssertTrue(options.exists)
        XCTAssertFalse(category.exists || weekly.exists || export.exists || delete.exists)
        capture("Thanksgiving single-day Edit event with More options collapsed", in: app)
        options.tap()
        XCTAssertTrue(controlText(category).contains("School closure"))
        XCTAssertLessThan(category.frame.midY, weekly.frame.midY)
        XCTAssertLessThan(weekly.frame.midY, export.frame.midY)
        XCTAssertLessThan(export.frame.midY, delete.frame.midY)
        export.tap()
        let systemEditor = app.navigationBars["New Event"]
        XCTAssertTrue(systemEditor.waitForExistence(timeout: 5))
        XCTAssertEqual(app.textViews["title-field"].value as? String, "Thanksgiving")
        systemEditor.buttons["cancel-button"].tap()
        XCTAssertTrue(export.waitForExistence(timeout: 5))
        weekly.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        options.tap()
        XCTAssertFalse(weekly.exists)
        options.tap()
        XCTAssertEqual(weekly.value as? String, "1")
        weekly.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        options.tap()
        title.tap()
        title.typeText(" dinner\n")
        app.buttons["calendar-event-save"].tap()

        let saved = app.buttons[eventID]
        let header = app.staticTexts["calendar-day-title"]
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        XCTAssertTrue(saved.label.hasPrefix("Thanksgiving dinner"), saved.label)
        XCTAssertTrue(header.label.contains("Thursday, November 26"))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-event-'")).count, 1)
        saved.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.5)).tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertFalse(category.exists || weekly.exists || export.exists || delete.exists)
        title.tap()
        title.typeText(" changed again")
        editor.buttons["calendar-event-back"].tap()
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        XCTAssertTrue(saved.label.hasPrefix("Thanksgiving dinner"))
        XCTAssertFalse(saved.label.contains("changed again"))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-event-'")).count, 1)
        XCTAssertTrue(header.label.contains("Thursday, November 26"))
        app.buttons["calendar-day-close"].tap()
        XCTAssertTrue(day.isSelected)
        XCTAssertTrue(app.staticTexts["November 2026"].exists)
        XCTAssertEqual(child.value as? String, "Everett")
    }

    func testEditingOneWeeklyEventPreservesItsCalendarAndAssignedChild() {
        let app = launch(november: true, eventSiblings: true)
        let first = app.buttons["calendar-day-2026-11-04"]
        let next = app.buttons["calendar-day-2026-11-11"]
        let name = "Guitar lesson"
        let event = eventRow(name, in: app)
        let save = app.buttons["Save"]
        first.tap()
        app.buttons["calendar-day-add-event"].tap()
        app.textFields["Event title"].typeText(name + "\n")
        openChildrenPicker(in: app)
        app.buttons["Avery"].tap()
        app.buttons["Riley"].tap()
        submitPicker(in: app)
        save.tap()

        XCTAssertTrue(event.waitForExistence(timeout: 5))
        event.tap()
        let options = app.buttons["More options"]
        bringIntoView(options, in: app)
        options.tap()
        let category = app.buttons["event-category"]
        category.tap()
        app.buttons["Other"].tap()
        let weekly = app.switches["Repeat weekly"].firstMatch
        bringIntoView(weekly, in: app)
        weekly.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(weekly.value as? String, "1")
        save.tap()

        XCTAssertTrue(event.waitForExistence(timeout: 5))
        event.tap()
        XCTAssertTrue(controlText(editorChildren(in: app)).contains("Everett"))
        XCTAssertFalse(category.exists)
        options.tap()
        XCTAssertTrue(controlText(category).contains("Other"))
        let scope = app.buttons["event-repeat-scope"]
        bringIntoView(scope, in: app)
        XCTAssertTrue(controlText(scope).contains("This event"))
        // Changing one title is an exception. Later weeks retain the original series.
        let title = app.textFields["Event title"]
        if !title.isHittable { app.swipeDown() }
        title.tap()
        title.typeText(" at home\n")
        save.tap()
        let edited = eventRow(name + " at home", in: app)
        XCTAssertTrue(edited.waitForExistence(timeout: 5))
        edited.tap()
        options.tap()
        XCTAssertTrue(controlText(category).contains("Other"))
        XCTAssertTrue(controlText(scope).contains("This event"))
        openChildrenPicker(in: app)
        checkChild("Everett", selected: true, in: app)
        checkChild("Avery", selected: false, in: app)
        checkChild("Riley", selected: false, in: app)
        submitPicker(in: app)
        app.buttons["calendar-event-back"].tap()
        app.buttons["calendar-day-close"].tap()

        app.buttons["Calendar options"].tap()
        app.buttons["Other"].tap()
        XCTAssertTrue(first.label.contains(name + " at home"))
        XCTAssertTrue(next.label.contains(name))
        XCTAssertFalse(next.label.contains("at home"))
        chooseCalendarChild("Avery", in: app)
        XCTAssertFalse(first.label.contains(name))
        XCTAssertFalse(next.label.contains(name))
    }
}

extension CalendarFlowTests {
    func testCombinedDayOffersSetupForOnlyTheUnscheduledChild() {
        let app = launch(november: true)
        let day = app.buttons["calendar-day-2026-11-04"]
        day.tap()
        XCTAssertTrue(stayHeading("Dad", children: ["Everett"], in: app).waitForExistence(timeout: 4))
        app.chooseStayChild("Avery")
        XCTAssertTrue(app.staticTexts["No overnight assigned"].exists)
        XCTAssertTrue(app.staticTexts["Avery"].exists)
        let finish = app.buttons["Finish schedule setup"]
        XCTAssertTrue(finish.isHittable)
        finish.tap()
        XCTAssertTrue(app.staticTexts["Avery’s schedule"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["schedule-child-picker"].exists)
    }

    func testCombinedDayBeforeAnyRotationBeginsListsEachUnscheduledChild() {
        let app = launch(november: true, siblingStay: "split-night")
        app.buttons["calendar-day-2026-11-24"].tap()
        XCTAssertTrue(app.staticTexts["No overnight assigned"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["Everett, Elijah, Jordon, Julio"].exists)
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "calendar-stay-child").count, 0)
        app.buttons["Edit schedule"].tap()
        for name in ["Everett", "Elijah", "Jordon", "Julio"] {
            XCTAssertTrue(app.buttons[name].exists)
        }
        app.buttons["Julio"].tap()
        XCTAssertTrue(app.staticTexts["Custody schedule"].waitForExistence(timeout: 4))
        let close = app.buttons["Close"]
        close.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).tap()
        let restoredDay = app.staticTexts["calendar-day-title"]
        XCTAssertTrue(restoredDay.waitForExistence(timeout: 5))
        XCTAssertTrue(restoredDay.label.contains("November 24"))
    }

    func testCombinedStayAndWeeklyPickupScopeMatchForTheChildrenWhoTransfer() {
        let app = launch(november: true, siblingStay: "split-night")
        let day = app.buttons["calendar-day-2026-11-27"]
        XCTAssertTrue(day.waitForExistence(timeout: 6))
        day.tap()
        let pickups = app.weekHandoffLabelsRestoringDay(on: "2026-11-27").filter { $0.contains("Alexis picks up") }
        XCTAssertEqual(pickups.count, 1)
        let pickup = pickups.first ?? ""
        for term in ["9:00", "Everett, Elijah, and Jordon"] {
            XCTAssertTrue(pickup.contains(term), pickup)
        }
        app.chooseStayChild("Everett")
        let adjust = dayAdjust(app, children: ["Everett"])
        bringIntoView(adjust, in: app)
        adjust.tap()
        XCTAssertTrue(app.navigationBars["Adjust schedule"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["swap-children"].value as? String, "Everett")
    }

    @MainActor
    func testStayStripIsReadOnlyAndVoiceOverSpeaksItsEntireDateRange() throws {
        continueAfterFailure = false
        let app = launch(november: true, siblingStay: "weekly-agenda", calendarNow: "2026-11-28T18:00:00Z",
                         asCoParent: true, weekCase: "initial-rotation")
        app.openHomeTab()
        let review = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'home-request-' AND label BEGINSWITH 'Initial schedule'")).firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 8))
        review.tap()
        app.buttons["initial-review-accept"].tap()
        app.tabBars.buttons["Calendar"].tap()
        let next = app.buttons["Next month"]
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        next.tap()
        app.buttons["calendar-day-2026-12-03"].tap()
        let strip = app.staticTexts["calendar-stay-dates"]
        XCTAssertTrue(strip.waitForExistence(timeout: 5))
        let summary = "3 nights with Patrick, Wednesday, December 2 through Friday, December 4, 2026"
        XCTAssertEqual(strip.label, summary)
        XCTAssertEqual(app.descendants(matching: .any)["calendar-stay-child"].firstMatch.value as? String,
                       "For Everett and Elijah")
        let dayInStrip = strip.coordinate(withNormalizedOffset: CGVector(dx: 0.64, dy: 0.78))
        dayInStrip.tap()
        XCTAssertTrue(app.staticTexts["calendar-day-title"].exists)
        XCTAssertTrue(dayAdjust(app).isHittable)

        #if compiler(>=6.4)
        if #available(iOS 27, *) {
            let service = XCUIDevice.shared.voiceOverService
            let wasEnabled = service.isEnabled
            defer { if !wasEnabled { try? service.disable() } }
            if !wasEnabled { try service.enable() }
            dayInStrip.tap()
            let spoken = try service.currentSpeech().utterance
            XCTAssertTrue(spoken.contains(summary), spoken)
        }
        #endif
    }

    func testDifferentStaysWithOneParentOpenDirectlyForTheirOwnChildren() {
        let app = launch(november: true, siblingStay: "split-night")
        let day = app.buttons["calendar-day-2026-11-25"]
        XCTAssertTrue(day.waitForExistence(timeout: 6))
        day.tap()
        XCTAssertTrue(app.staticTexts["calendar-day-title"].waitForExistence(timeout: 5))
        let rows = app.descendants(matching: .any).matching(identifier: "calendar-stay-child")
        XCTAssertEqual(rows.count, 1)

        for (expectedChildren, staySummary) in [
            ("Julio", "1 night with Patrick, Wednesday, November 25, 2026"),
            ("Everett, Elijah, Jordon", "2 nights with Patrick, Wednesday, November 25 through Thursday, November 26, 2026")
        ] {
            let names = expectedChildren.components(separatedBy: ", ")
            app.chooseStayChild(names[0])
            let heading = stayHeading("Patrick", children: names, in: app)
            XCTAssertEqual(heading.label, names.count == 1 ? "With Patrick, 1 night" : "With Patrick, 2 nights")
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "identifier == 'calendar-stay-dates' AND label == %@", staySummary)).firstMatch.exists)
            let adjust = dayAdjust(app, children: names)
            bringIntoView(adjust, in: app)
            adjust.tap()
            XCTAssertTrue(app.navigationBars["Adjust schedule"].waitForExistence(timeout: 5))
            XCTAssertEqual(app.buttons["swap-children"].value as? String, expectedChildren)
            app.buttons["swap-back"].tap()
            XCTAssertTrue(app.staticTexts["calendar-day-title"].label.contains("November 25"))
        }
        app.buttons["calendar-day-close"].tap()
        XCTAssertTrue(day.isSelected)
    }

    func testDecemberFirstSharedNightOpensEachChildsFullStayAndSwap() throws {
        let app = launch(november: true, siblingStay: "december-ranges")
        app.buttons["Next month"].tap()
        let day = app.buttons["calendar-day-2026-12-01"]
        XCTAssertTrue(day.waitForExistence(timeout: 5))
        XCTAssertFalse(day.label.contains("Split night"), day.label)
        let blue = try pixelBounds(in: day) { r, g, b in b > r + 15 && b > g + 7 }
        XCTAssertEqual(blue.width, day.frame.width, accuracy: 2)
        day.tap()
        let title = app.staticTexts["calendar-day-title"]
        let rows = app.descendants(matching: .any).matching(identifier: "calendar-stay-child")
        XCTAssertTrue(app.staticTexts["calendar-day-title"].waitForExistence(timeout: 5))
        XCTAssertEqual(rows.count, 1)
        capture("December 1 overnight with different stay ranges", in: app)

        func checkPickup(_ date: String, time: String, location: String) {
            let pickup = app.descendants(matching: .any)["stay-pickup-" + date].firstMatch
            let label = pickup.label.replacingOccurrences(of: "\u{202F}", with: " ")
            for value in [time, "Driver not set", location] {
                XCTAssertTrue(label.contains(value), label)
            }
        }

        for (child, staySummary) in [
            ("Everett", "3 nights with Patrick, Sunday, November 29 through Tuesday, December 1, 2026"),
            ("Julan", "3 nights with Patrick, Tuesday, December 1 through Thursday, December 3, 2026")
        ] {
            app.chooseStayChild(child)
            XCTAssertTrue(stayHeading("Patrick", children: [child], in: app).exists)
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "identifier == 'calendar-stay-dates' AND label == %@", staySummary)).firstMatch.exists)
            app.buttons["calendar-day-close"].tap()
            chooseCalendarChild(child, in: app)
            day.tap()
            app.openWeeklyHandoffFromDay(on: child == "Everett" ? "2026-11-29" : "2026-12-01")
            let stay = app.navigationBars["Stay details"]
            XCTAssertTrue(stay.waitForExistence(timeout: 4))
            XCTAssertEqual(app.descendants(matching: .any)["calendar-stay-child"].firstMatch.value as? String, "For " + child)
            let first = child == "Everett" ? "2026-11-29" : "2026-12-01"
            let last = child == "Everett" ? "2026-12-01" : "2026-12-03"
            let calendar = app.scrollViews["calendar-stay-content"]
            XCTAssertTrue(calendar.buttons["week-date-" + first].isSelected)
            for night in [first, last] {
                let value = calendar.buttons["week-date-" + night].value as? String ?? ""
                XCTAssertTrue(value.contains(child) && value.contains("Patrick"), value)
            }
            XCTAssertEqual(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'stay-pickup-'")).count, 2)
            if child == "Everett" {
                checkPickup("2026-11-29", time: "8:00 AM", location: "North Library")
                checkPickup("2026-12-02", time: "9:00 AM", location: "School entrance")
            } else {
                checkPickup("2026-12-01", time: "10:00 AM", location: "South Library")
                checkPickup("2026-12-04", time: "4:00 PM", location: "Community center")
            }
            app.buttons["calendar-stay-adjust"].tap()
            let swap = app.navigationBars["Adjust schedule"]
            XCTAssertTrue(swap.waitForExistence(timeout: 5))
            let children = app.buttons["swap-children"]
            XCTAssertEqual(children.value as? String, child)
            children.tap()
            checkChild("Everett", selected: child == "Everett", in: app)
            checkChild("Julan", selected: child == "Julan", in: app)
            submitPicker(in: app)
            app.buttons["swap-back"].tap()
            XCTAssertTrue(stay.waitForExistence(timeout: 4))
            app.buttons["calendar-stay-back"].tap()
            XCTAssertEqual(title.label, child == "Everett" ? "Sunday, November 29, 2026" : "Tuesday, December 1, 2026")
            app.buttons["calendar-day-close"].tap()
            app.buttons["calendar-mode-month"].tap()
            chooseCalendarChild("All children", in: app)
            day.tap()
        }
        app.buttons["calendar-day-close"].tap()
        XCTAssertTrue(app.staticTexts["December 2026"].exists)
        XCTAssertTrue(day.isSelected)
        XCTAssertEqual(app.buttons["calendar-child-picker"].value as? String, "All children")
    }

    func testGuidedPicturedReturnExchangeAfterSubmission() {
        continueAfterFailure = false
        let app = launch(november: true, siblingStay: "swap-week")
        selectPicturedReturnNights(in: app)
        app.buttons["swap-picker-done"].tap()
        compareSubmittedReview("pictured cover and return three for three", cover: ["2026-11-23", "2026-11-24", "2026-11-27"],
                               returns: ["2026-11-30", "2026-12-01", "2026-12-18"], in: app, sender: "Dad", recipient: "Mom")
    }

    func testGuidedReturnFirstExchangeAfterSubmission() {
        continueAfterFailure = false
        let app = launch(november: true, siblingStay: "swap-week")
        openNovemberSwap(on: "2026-11-23", in: app)
        app.buttons["swap-taking"].tap()
        app.buttons["swap-night-2026-11-30"].tap()
        app.buttons["swap-picker-done"].tap()
        app.buttons["swap-night-2026-11-24"].tap()
        app.buttons["swap-picker-done"].tap()
        compareSubmittedReview("guided return first one for one", cover: ["2026-11-24"],
                               returns: ["2026-11-30"], in: app, sender: "Dad", recipient: "Mom")
    }

    func testGuidedReturnReviewCreatesOneRequestAndRestoresCalendar() {
        let app = launch(november: true, siblingStay: "swap-week")
        let originalFilter = app.buttons["calendar-child-picker"].value as? String
        XCTAssertEqual(originalFilter, "All children")
        selectPicturedReturnNights(in: app)
        app.buttons["swap-picker-done"].tap()
        let send = app.buttons["swap-review-send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        XCTAssertEqual(send.label, "Send request to Mom")
        send.doubleTap()
        verifySentSwap(to: "Mom", in: app)
        XCTAssertTrue(app.buttons["calendar-day-2026-11-23"].isSelected)
        XCTAssertEqual(app.buttons["calendar-child-picker"].value as? String, originalFilter)
        app.openHomeTab()
        let homeRequests = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'home-request-'"))
        XCTAssertEqual(homeRequests.count, 1)
        let requestID = homeRequests.firstMatch.identifier.replacingOccurrences(of: "home-request-", with: "calendar-day-pending-")
        let pending = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-pending-'"))

        app.terminate()
        app.launchCalendar()
        chooseCalendarChild("Avery", in: app)
        XCTAssertTrue(app.buttons["calendar-day-2026-11-23"].label.contains("Dad"))
        XCTAssertTrue(app.buttons["calendar-day-2026-11-30"].label.contains("Mom"))
        app.buttons["calendar-day-2026-11-30"].tap()
        XCTAssertTrue(pending.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending.firstMatch.identifier, requestID)
    }
}

extension CalendarFlowTests {
    private func reservedNightsFamily(swap: String, pickup: String?, recipient: Bool = false,
                                      largeText: Bool = false, calendarNow: String? = nil, stayViaHandoff: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["TW_TEST_RUN"] = UUID().uuidString
        app.launchEnvironment["TW_TEST_SKIP_SETUP"] = "1"
        app.launchEnvironment["TW_TEST_JOINED_FAMILY"] = "1"
        app.launchEnvironment["TW_TEST_CALENDAR_NOVEMBER"] = "1"
        app.launchEnvironment["TW_TEST_SIBLING_STAY"] = "pending-swaps"
        app.launchEnvironment["TW_TEST_PENDING_SWAP"] = swap
        app.launchEnvironment["TW_TEST_PENDING_PICKUP"] = pickup
        if recipient { app.launchEnvironment["TW_TEST_SWAP_RECIPIENT"] = "1" }
        if largeText { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launchEnvironment["TW_TEST_CALENDAR_NOW"] = calendarNow
        if stayViaHandoff { app.launchEnvironment["TW_TEST_STAY_VIA_HANDOFF"] = "1" }
        app.launchCalendar()
        return app
    }

    private func revealSwapMonthControl(_ element: XCUIElement, in app: XCUIApplication) {
        let scroll = app.scrollViews["swap-month-content"]
        for _ in 0..<8 where !element.isHittable {
            if element.exists && element.frame.midY < scroll.frame.midY {
                scroll.swipeDown()
            } else {
                scroll.swipeUp()
            }
        }
        XCTAssertTrue(element.isHittable, element.identifier)
    }

    private func inspectPendingNight(_ night: XCUIElement, reason: String, in app: XCUIApplication) -> XCUIElement {
        revealSwapMonthControl(night, in: app)
        XCTAssertEqual(night.value as? String, reason)
        night.tap()
        let message = app.staticTexts["swap-month-inspection-reason"]
        XCTAssertTrue(message.waitForExistence(timeout: 4))
        XCTAssertEqual(message.label, reason)
        let link = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'swap-inspected-request-'")).firstMatch
        XCTAssertTrue(link.isHittable)
        return link
    }

    func testPendingNightKeepsDateCaregiverAndActionAtLargeText() {
        continueAfterFailure = false
        let app = reservedNightsFamily(swap: "1", pickup: nil, largeText: true)
        let date = app.buttons["calendar-day-2026-11-25"]
        bringIntoView(date, in: app)
        date.tap()
        let adjust = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-adjust-'")).firstMatch
        bringIntoView(adjust, in: app)
        adjust.tap()
        let cover = app.buttons["swap-giving"]
        bringIntoView(cover, in: app)
        cover.tap()
        let reserved = app.buttons["swap-night-2026-11-26"]
        let link = inspectPendingNight(reserved, reason: "A swap is pending for this night.", in: app)
        XCTAssertTrue(reserved.label.contains("November 26") && reserved.label.contains("Patrick"), reserved.label)
        XCTAssertGreaterThanOrEqual(reserved.frame.height, 44)
        XCTAssertEqual(app.staticTexts["swap-month-inspection-date"].label, "Nov 26 unavailable")
        XCTAssertEqual(app.staticTexts["swap-selected-count"].label, "0 cover nights selected")
        link.tap()
        XCTAssertTrue(app.staticTexts["schedule-request-status"].waitForExistence(timeout: 5))
        app.buttons["schedule-request-back"].tap()
        XCTAssertTrue(app.buttons["swap-picker-done"].isHittable)
        XCTAssertFalse(app.buttons["swap-picker-done"].isEnabled)
        XCTAssertEqual(app.staticTexts["swap-month-title"].label, "November 2026")
    }

    func testReservedPickerOpensSharedReceiptAndPreservesMonthAndSelection() {
        continueAfterFailure = false
        let app = reservedNightsFamily(swap: "1", pickup: "1")
        app.buttons["calendar-day-2026-11-25"].tap()
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-adjust-'")).firstMatch.tap()
        app.buttons["swap-taking"].tap()
        let forward = app.buttons["swap-picker-done"]
        let summary = app.staticTexts["swap-selected-count"]
        let month = app.staticTexts["swap-month-title"]
        let swapReason = "A swap is pending for this night."
        for number in 25...28 {
            let night = app.buttons["swap-night-2026-11-" + String(number)]
            XCTAssertEqual(night.value as? String, swapReason)
            XCTAssertTrue(night.label.contains(number < 27 ? "Patrick" : "Alexis"), night.label)
        }
        XCTAssertFalse(forward.isEnabled)
        XCTAssertEqual(summary.label, "0 return nights selected")
        XCTAssertFalse(app.staticTexts["swap-month-inspection-reason"].exists)

        let sunday = app.buttons["swap-night-2026-11-29"]
        revealSwapMonthControl(sunday, in: app)
        sunday.tap()
        XCTAssertTrue(sunday.isSelected)
        for number in [25, 27] {
            let night = app.buttons["swap-night-2026-11-" + String(number)]
            let link = inspectPendingNight(night, reason: swapReason, in: app)
            XCTAssertEqual(summary.label, "1 return night selected")
            link.tap()
            let status = app.staticTexts["schedule-request-status"]
            XCTAssertTrue(status.waitForExistence(timeout: 4))
            XCTAssertEqual(status.label, "Waiting for Alexis")
            XCTAssertEqual(app.staticTexts["schedule-request-children"].label, "For Everett, Elijah, Jordon, and Julio")
            app.buttons["schedule-request-back"].tap()
            XCTAssertFalse(app.staticTexts["swap-month-inspection-date"].exists)
            XCTAssertEqual(month.label, "November 2026")
            XCTAssertTrue(sunday.isSelected)
        }

        let next = app.buttons["Next month"].firstMatch
        revealSwapMonthControl(next, in: app)
        next.tap()
        XCTAssertEqual(month.label, "December 2026")
        let pickup = app.buttons["swap-night-2026-12-12"]
        let link = inspectPendingNight(pickup, reason: "A pickup change is pending for this date.", in: app)
        link.tap()
        XCTAssertTrue(app.navigationBars["Schedule request"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.staticTexts["schedule-request-children"].label, "For Everett")
        app.buttons["schedule-request-back"].tap()
        XCTAssertEqual(month.label, "December 2026")
        XCTAssertEqual(summary.label, "1 return night selected")
    }

    func testAcceptFromDayReturnsToTheSameNightWithItsNewCaregiver() {
        continueAfterFailure = false
        let app = reservedNightsFamily(swap: "1", pickup: nil, recipient: true)
        chooseCalendarChild("Everett", in: app)
        let date = app.buttons["calendar-day-2026-11-25"]
        date.tap()
        let request = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-pending-'")).firstMatch
        bringIntoView(request, in: app)
        request.tap()
        app.buttons["schedule-request-approve"].tap()
        XCTAssertTrue(app.staticTexts["swap-accepted-confirmation"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["calendar-day-title"].label.contains("November 25"))
        XCTAssertFalse(request.exists)
        XCTAssertTrue(app.descendants(matching: .any)["calendar-stay-child"].firstMatch.label.contains("Alexis"))
        app.buttons["calendar-day-close"].tap()
        XCTAssertTrue(date.isSelected)
        XCTAssertEqual(app.buttons["calendar-child-picker"].value as? String, "Everett")
    }

    func testAcceptFromNightPickerRetainsDraftAndReleasesReservedNights() {
        continueAfterFailure = false
        let app = reservedNightsFamily(swap: "1", pickup: nil, recipient: true)
        app.buttons["calendar-day-2026-11-25"].tap()
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-adjust-'")).firstMatch.tap()
        app.buttons["swap-giving"].tap()
        let month = app.staticTexts["swap-month-title"]
        let sunday = app.buttons["swap-night-2026-11-29"]
        revealSwapMonthControl(sunday, in: app)
        sunday.tap()
        let wednesday = app.buttons["swap-night-2026-11-25"]
        let link = inspectPendingNight(wednesday, reason: "A swap is pending for this night.", in: app)
        link.tap()
        app.buttons["schedule-request-approve"].tap()
        let confirmation = app.staticTexts["swap-accepted-confirmation"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 4))
        let continueButton = app.buttons["swap-picker-done"]
        XCTAssertGreaterThanOrEqual(continueButton.frame.minY - confirmation.frame.maxY, 11)
        XCTAssertTrue(continueButton.isHittable)
        XCTAssertEqual(month.label, "November 2026")
        XCTAssertTrue(sunday.isSelected)
        XCTAssertEqual(wednesday.value as? String, "Available")
        XCTAssertTrue(wednesday.label.contains("Alexis"))
        XCTAssertFalse(app.staticTexts["swap-month-inspection-reason"].exists)
        XCTAssertFalse(app.buttons["accepted-swap-calendar"].exists)
    }

    func testPickerBlocksOtherSiblingsExactDatesAndOpensDistinctRequestsAsRecipient() {
        continueAfterFailure = false
        let app = reservedNightsFamily(swap: "gaps", pickup: "2026-11-28", recipient: true)
        chooseCalendarChild("Julio", in: app)
        app.buttons["calendar-day-2026-11-26"].tap()
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-adjust-'")).firstMatch.tap()
        app.buttons["swap-giving"].tap()
        // The server reserves Everett’s exact dates across the family, including Julio.
        let friday = app.buttons["swap-night-2026-11-27"]
        let saturday = app.buttons["swap-night-2026-11-28"]
        let sunday = app.buttons["swap-night-2026-11-29"]
        revealSwapMonthControl(sunday, in: app)
        sunday.tap()
        let swapReason = "A swap is pending for this night."
        for (night, reason, title) in [(friday, swapReason, "Swap request"),
                                       (saturday, "A pickup change is pending for this date.", "Schedule request")] {
            let link = inspectPendingNight(night, reason: reason, in: app)
            link.tap()
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 4))
            XCTAssertEqual(app.staticTexts["schedule-request-children"].label, "For Everett")
            XCTAssertTrue(app.buttons["schedule-request-approve"].isEnabled)
            if title == "Swap request" {
                XCTAssertEqual(app.staticTexts["schedule-request-status"].label, "Patrick requested a swap")
                XCTAssertFalse(app.buttons["schedule-request-withdraw"].exists)
            }
            app.buttons["schedule-request-back"].tap()
            XCTAssertTrue(sunday.isSelected)
            XCTAssertEqual(app.staticTexts["swap-month-title"].label, "November 2026")
        }
        app.buttons["swap-selection-back"].tap()
        app.buttons["swap-taking"].tap()
        XCTAssertEqual(app.buttons["swap-night-2026-11-25"].value as? String, swapReason)
        let gap = app.buttons["swap-night-2026-11-26"]
        XCTAssertEqual(gap.value as? String, "Available")
        revealSwapMonthControl(gap, in: app)
        gap.tap()
        XCTAssertTrue(gap.isSelected)
        XCTAssertEqual(app.staticTexts["swap-cover-count"].label, "Patrick would cover 1 night.")
    }

    func testIncomingReviewClosesBackToDayAndStayAtTheirOriginalHeight() {
        continueAfterFailure = false
        let app = reservedNightsFamily(swap: "1", pickup: nil, recipient: true, calendarNow: "2026-11-25T18:00:00Z", stayViaHandoff: true)
        chooseCalendarChild("Everett", in: app)
        let night = app.buttons["calendar-day-2026-11-25"]
        night.tap()
        let dayTitle = app.staticTexts["calendar-day-title"]
        let dayRequest = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-pending-'")).firstMatch
        let dayY = dayTitle.frame.minY
        dayRequest.tap()
        let heading = app.staticTexts["schedule-request-status"]
        XCTAssertEqual(heading.label, "Patrick requested a swap")
        app.buttons["schedule-request-close"].tap()
        XCTAssertTrue(dayRequest.waitForExistence(timeout: 4))
        XCTAssertEqual(dayTitle.frame.minY, dayY, accuracy: 4)
        XCTAssertTrue(night.isSelected)

        app.openWeeklyHandoff(on: "2026-11-25")
        let stayTitle = app.navigationBars["Stay details"]
        let stayRequest = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-stay-pending-'")).firstMatch
        bringIntoView(stayRequest, in: app)
        let stayY = stayTitle.frame.minY
        stayRequest.tap()
        XCTAssertEqual(heading.label, "Patrick requested a swap")
        app.buttons["schedule-request-close"].tap()
        XCTAssertTrue(stayRequest.waitForExistence(timeout: 4))
        XCTAssertEqual(stayTitle.frame.minY, stayY, accuracy: 4)
        app.buttons["calendar-stay-close"].tap()
        app.buttons["calendar-mode-month"].tap()
        XCTAssertTrue(night.isSelected)
        XCTAssertEqual(app.buttons["calendar-child-picker"].value as? String, "Everett")
    }
}

#if THEIRWEEK_POSTGREST_INTEGRATION && DEBUG && targetEnvironment(simulator)
extension CalendarFlowTests {
    @MainActor func testOpenReviewObservesAuthenticatedSenderWithdrawal() async throws {
        continueAfterFailure = false
        let path = URL.cachesDirectory.appending(path: "TheirWeekTestSender.json")
        let sender = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: path)) as? [String: Any])
        try FileManager.default.removeItem(at: path)
        let gateway = try XCTUnwrap(URL(string: XCTUnwrap(sender["gatewayURL"] as? String)))
        XCTAssertEqual(gateway.host, "127.0.0.1")
        let withdrawal = try XCTUnwrap(sender["withdraw"] as? [String: Any])
        let proposalID = try XCTUnwrap(withdrawal["p_id"] as? String)
        let app = XCUIApplication()
        app.launchEnvironment = ["TW_TEST_RUN": UUID().uuidString, "TW_TEST_SKIP_SETUP": "1",
                                 "TW_TEST_CALENDAR_NOVEMBER": "1", "TW_WIRE_REVIEW": "1"]
        app.launchCalendar()
        app.openHomeRequestList()
        let row = app.buttons["schedule-request-" + proposalID]
        XCTAssertTrue(row.label.contains("Review"))
        row.tap()
        let status = app.staticTexts["schedule-request-status"]
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertTrue(status.label.contains("requested a swap"), status.label)
        XCTAssertEqual(app.staticTexts["swap-review-count-return"].label, "1 night")
        XCTAssertEqual(app.staticTexts["swap-review-count-cover"].label, "1 night")
        XCTAssertTrue(app.buttons["schedule-request-approve"].isEnabled)
        XCTAssertTrue(app.buttons["schedule-request-decline"].isEnabled)
        app.buttons["schedule-request-close"].tap()
        XCTAssertTrue(row.exists && row.label.contains("Review"))
        row.tap()
        XCTAssertTrue(status.label.contains("requested a swap"))

        let jwt = try XCTUnwrap(sender["jwt"] as? String)
        func sendAsRequester(_ operation: [String: Any]) async throws -> [String: String] {
            var request = URLRequest(url: gateway.appending(path: "rest/v1/rpc/put_record"))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer " + jwt, forHTTPHeaderField: "Authorization")
            request.httpBody = try JSONSerialization.data(withJSONObject: operation)
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let committed = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(committed["id"] as? String, proposalID)
            return try XCTUnwrap(committed["payload"] as? [String: String])
        }
        let edit = try XCTUnwrap(sender["edit"] as? [String: Any])
        let saved = try await sendAsRequester(edit)
        XCTAssertEqual(saved["status"], "pending")
        let resized = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == '2 nights'"),
                                                object: app.staticTexts["swap-review-count-return"])
        await fulfillment(of: [resized], timeout: 40)
        XCTAssertEqual(app.staticTexts["swap-review-count-cover"].label, "1 night")
        XCTAssertTrue(app.buttons["schedule-request-approve"].isEnabled)
        let final = try await sendAsRequester(withdrawal)
        XCTAssertEqual(final["status"], "withdrawn")
        XCTAssertEqual(final["submittedAt"], saved["submittedAt"])

        // Wait on the app's normal foreground refresh while the same sheet stays open.
        let resolved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == 'Withdrawn'"), object: status)
        await fulfillment(of: [resolved], timeout: 40)
        XCTAssertFalse(app.buttons["schedule-request-approve"].exists)
        XCTAssertFalse(app.buttons["schedule-request-decline"].exists)
        XCTAssertFalse(app.buttons["schedule-request-withdraw"].exists)
        app.buttons["schedule-request-close"].tap()
        XCTAssertTrue(app.staticTexts["History"].exists)
        XCTAssertTrue(row.label.contains("Withdrawn"))
        app.buttons["schedule-requests-close"].tap()
        XCTAssertFalse(app.buttons["home-request-" + proposalID].exists)
        app.tabBars.buttons["Calendar"].tap()
        app.buttons["calendar-mode-month"].tap()
        let displayedDay = app.buttons["calendar-day-2026-11-25"]
        for _ in 0..<4 where !displayedDay.isHittable { app.swipeDown() }
        displayedDay.tap()
        let adjust = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-adjust-'")).firstMatch
        bringIntoView(adjust, in: app)
        adjust.tap()
        app.buttons["swap-taking"].tap()
        let released = app.buttons["swap-night-2026-11-25"]
        XCTAssertEqual(released.value as? String, "Available")
        released.tap()
        XCTAssertTrue(released.isSelected)
    }
}
#endif

extension CalendarFlowTests {
    func testCounterproposalsPreserveTheNamedCaregiverChoice() {
        continueAfterFailure = false
        for pickup in [false, true] {
            let app = pickup ? reservedNightsFamily(swap: "1", pickup: "1", recipient: true)
                             : launch(november: true, pendingCustody: "other", siblingStay: "shared")
            app.openHomeTab()
            let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'home-request-'"))
            let row = pickup ? rows.matching(NSPredicate(format: "label CONTAINS 'Pickup change'")).firstMatch : rows.firstMatch
            bringIntoView(row, in: app)
            row.tap()
            let counter = app.buttons["Counterproposal"]
            bringIntoView(counter, in: app)
            counter.tap()
            let title = pickup ? "Pickup by" : "Stays with"
            let menu = app.buttons[title]
            XCTAssertTrue(menu.waitForExistence(timeout: 6))
            let names = pickup ? ["Patrick", "Alexis"] : ["Mom", "Dad"]
            guard let initial = menu.value as? String, let other = names.first(where: { $0 != initial }) else {
                XCTFail("Missing selected caregiver in " + title)
                return
            }
            XCTAssertTrue(names.contains(initial), initial)
            menu.tap()
            XCTAssertTrue(app.buttons[initial].waitForExistence(timeout: 4))
            capture(title + " counterproposal choices", in: app)
            app.buttons[other].tap()
            XCTAssertEqual(menu.value as? String, other)
            XCTAssertFalse(app.buttons[other].exists)
            if pickup {
                app.buttons["Request"].tap()
            } else {
                app.navigationBars.buttons["Cancel"].tap()
            }
            XCTAssertTrue(counter.waitForExistence(timeout: 5))
            app.terminate()
        }
    }
}

extension CalendarFlowTests {
    func testFiveNightSummariesClearTheFixedPickerAction() {
        verifyFiveNightSummaries(accessibilitySize: false)
    }

    func testFiveNightSummariesScrollAboveTheActionAtMaximumTextSize() {
        verifyFiveNightSummaries(accessibilitySize: true)
    }

    private func verifyFiveNightSummaries(accessibilitySize: Bool) {
        continueAfterFailure = false
        let app = launch(november: true, largeText: accessibilitySize, siblingStay: "swap-tiles")
        if accessibilitySize {
            app.openFamilySettings()
            app.buttons["Appearance"].tap()
            app.buttons["Dark"].tap()
            app.tabBars.buttons["Calendar"].tap()
        }
        let deviceState = accessibilitySize ? "SE AX5" : "Default"
        let date = app.buttons["calendar-day-2026-11-25"]
        bringIntoView(date, in: app)
        date.tap()
        let adjust = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-adjust-'")).firstMatch
        bringIntoView(adjust, in: app)
        adjust.tap()
        if !accessibilitySize { capture("02-01 Swap days", in: app) }
        let cover = app.buttons["swap-giving"]
        bringIntoView(cover, in: app)
        cover.tap()

        let list = app.scrollViews["swap-month-content"]
        let action = app.buttons["swap-picker-done"]
        let count = app.staticTexts["swap-selected-count"]
        let overflow = app.buttons["swap-selected-more"]

        func reveal(_ item: XCUIElement) {
            let viewport = list.frame
            let top = max(viewport.minY, app.buttons["swap-selection-back"].frame.maxY)
            let bottom = min(viewport.maxY, action.frame.minY)
            let middle = (top + bottom) / 2
            let screen = app.coordinate(withNormalizedOffset: .zero)
            for _ in 0..<15 {
                let rect = item.frame
                if item.isHittable, rect.midY >= top + 4, rect.midY <= bottom - 4 { return }
                let delta = min((bottom - top) * 0.5, max(32, abs(rect.midY - middle) * 0.65))
                let movement = rect.midY < middle ? -delta : delta
                let start = screen.withOffset(CGVector(dx: viewport.minX + 5, dy: middle + movement / 2))
                let end = screen.withOffset(CGVector(dx: viewport.minX + 5, dy: middle - movement / 2))
                start.press(forDuration: 0, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.15)
            }
            XCTFail("Could not reach " + item.identifier)
        }
        func tapNights(_ keys: [String]) {
            for key in keys {
                let row = app.buttons["swap-night-" + key]
                reveal(row)
                row.tap()
                XCTAssertTrue(row.isSelected, key)
            }
        }
        func changeMonth(_ label: String) {
            let arrow = list.buttons[label]
            reveal(arrow)
            arrow.tap()
        }
        func checkSummary(id: String, side: String, helper: XCUIElement, helperText: String, firstKey: String) {
            let firstChip = app.buttons["swap-chip-" + firstKey]
            let title = app.staticTexts["swap-picker-title"]
            reveal(title)
            let top = max(list.frame.minY, app.buttons["swap-selection-back"].frame.maxY)
            for _ in 0..<8 where title.frame.minY < top {
                let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.25))
                let end = list.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.85))
                start.press(forDuration: 0, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.25)
            }
            XCTAssertGreaterThanOrEqual(title.frame.minY, top, "The full caregiver heading must be visible at rest.")
            XCTAssertEqual(count.label, "5 " + side + " nights selected")
            XCTAssertEqual(helper.label, helperText)
            XCTAssertTrue(action.isHittable && action.isEnabled)
            let name = id + " " + side + " nights - " + deviceState
            capture(name + " - rest", in: app)
            if !accessibilitySize && app.frame.width >= 390 && app.frame.height >= 844 {
                XCTAssertGreaterThanOrEqual(count.frame.minY, list.frame.minY)
                XCTAssertLessThanOrEqual(firstChip.frame.maxY, list.frame.maxY + 1)
                XCTAssertLessThanOrEqual(helper.frame.maxY, list.frame.maxY + 1)
                XCTAssertTrue(firstChip.isHittable && overflow.isHittable)
            }
            reveal(helper)
            if helper.frame.maxY > action.frame.minY - 23 { list.swipeUp() }
            XCTAssertGreaterThanOrEqual(count.frame.minY, list.frame.minY - 1)
            XCTAssertLessThanOrEqual(helper.frame.maxY, list.frame.maxY + 1)
            XCTAssertGreaterThanOrEqual(action.frame.minY - helper.frame.maxY, 23)
            XCTAssertTrue(overflow.isHittable)
            capture(name + " - end", in: app)
            overflow.tap()
            XCTAssertEqual(app.staticTexts["swap-selected-count-summary"].label, "5 nights selected")
            app.buttons["swap-selected-cancel"].tap()
            if firstChip.exists {
                reveal(firstChip)
                firstChip.tap()
            } else {
                overflow.tap()
                let tile = app.buttons["swap-selected-night-" + firstKey]
                let editorList = app.scrollViews["swap-selected-dates-scroll"]
                XCTAssertTrue(editorList.waitForExistence(timeout: 4))
                let done = app.buttons["swap-selected-done"]
                for _ in 0..<10 {
                    let top = max(done.frame.maxY, editorList.frame.minY) + 6
                    let bottom = min(app.frame.maxY, editorList.frame.maxY) - 12
                    if tile.exists, tile.isHittable,
                       tile.frame.minY >= top, tile.frame.maxY <= bottom { break }
                    let scrollDown = !tile.exists || tile.frame.midY > (top + bottom) / 2
                    let from = editorList.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: scrollDown ? 0.68 : 0.4))
                    let to = editorList.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: scrollDown ? 0.4 : 0.68))
                    from.press(forDuration: 0, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.3)
                }
                XCTAssertTrue(tile.isHittable && tile.isSelected)
                XCTAssertGreaterThan(tile.frame.midY, done.frame.maxY)
                tile.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                XCTAssertFalse(tile.isSelected)
                XCTAssertEqual(app.staticTexts["swap-selected-count-summary"].label, "4 nights selected")
                done.tap()
            }
            XCTAssertEqual(count.label, "4 " + side + " nights selected")
            let removed = app.buttons["swap-night-" + firstKey]
            if !removed.exists { changeMonth("Previous month") }
            reveal(removed)
            XCTAssertFalse(removed.isSelected)
            removed.tap()
            XCTAssertEqual(count.label, "5 " + side + " nights selected")
        }

        tapNights(["2026-11-25", "2026-11-26"])
        changeMonth("Next month")
        tapNights(["2026-12-04", "2026-12-05", "2026-12-06"])
        checkSummary(id: "02-02", side: "cover", helper: app.staticTexts["swap-month-breakdown"],
                     helperText: "3 this month · 2 in other months", firstKey: "2026-11-25")
        XCTAssertEqual(action.label, "Choose return nights")
        action.tap()

        tapNights(["2026-11-27", "2026-11-28", "2026-11-29"])
        changeMonth("Next month")
        tapNights(["2026-12-02", "2026-12-03"])
        changeMonth("Previous month")
        checkSummary(id: "02-04", side: "return", helper: app.staticTexts["swap-cover-count"],
                     helperText: "Alexis would cover 5 nights.", firstKey: "2026-11-27")
        XCTAssertEqual(action.label, "Review swap")
        action.tap()
        XCTAssertTrue(app.navigationBars["Review swap"].waitForExistence(timeout: 6))
        if !accessibilitySize {
            capture("02-06 Review swap", in: app)
            _ = expandSwapReview(in: app)
            capture("02-07 Chronological breakdown", in: app)
        } else {
            compareSubmittedReview("five for five at maximum text",
                                   cover: ["2026-11-25", "2026-11-26", "2026-12-04", "2026-12-05", "2026-12-06"],
                                   returns: ["2026-11-27", "2026-11-28", "2026-11-29", "2026-12-02", "2026-12-03"],
                                   in: app)
        }
    }
}

extension CalendarFlowTests {
    private func openReferenceMonthPicker(asAlexis: Bool = false, returnFirst: Bool = false, fromStay: Bool = false,
                                          child: String? = nil, today: String = "2026-11-23",
                                          theme: String = "Dark") -> XCUIApplication {
        let app = XCUIApplication()
        let family = UUID()
        app.launchEnvironment = [
            "TW_TEST_RUN": family.uuidString, "TW_TEST_JOINED_FAMILY": "1", "TW_TEST_SKIP_SETUP": "1",
            "TW_TEST_CALENDAR_NOVEMBER": "1", "TW_TEST_SIBLING_STAY": "pending-swaps",
            "TW_TEST_PENDING_SWAP": "month-picker", "TW_TEST_CALENDAR_NOW": today + "T16:20:00Z"
        ]
        if asAlexis { app.launchEnvironment["TW_TEST_SWAP_RECIPIENT"] = "1" }
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.large.rawValue]
        for discriminator: UInt8 in [1, 3] {
            var bytes = family.uuid
            bytes.15 ^= discriminator
            let key = "-appearance." + UUID(uuid: bytes).uuidString.lowercased()
            app.launchArguments += [key + ".mode", theme, key + ".dark", "blue"]
        }
        if fromStay { app.launchEnvironment["TW_TEST_STAY_VIA_HANDOFF"] = "1" }
        app.launchCalendar()
        if let child { chooseCalendarChild(child, in: app) }
        let day = app.buttons["calendar-day-2026-11-23"]
        XCTAssertTrue(day.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["calendar-day-" + today].label.contains("Today"))
        day.tap()
        if fromStay {
            app.openWeeklyHandoff(on: "2026-11-23")
            app.buttons["calendar-stay-adjust"].tap()
        } else {
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-adjust-'")).firstMatch.tap()
        }
        XCTAssertEqual(app.buttons["swap-children"].value as? String, child ?? "All children")
        app.buttons[returnFirst ? "swap-taking" : "swap-giving"].tap()
        XCTAssertTrue(app.staticTexts["swap-month-title"].waitForExistence(timeout: 5))
        return app
    }

    @MainActor
    func testTodayInSelectedAndPendingNightPickers() async throws {
        continueAfterFailure = false
        for (pending, theme) in [(false, "Dark"), (false, "Light"), (true, "Dark"), (true, "Light")] {
            let date = pending ? "2026-11-24" : "2026-11-28"
            let app = openReferenceMonthPicker(today: date, theme: theme)
            let cell = app.buttons["swap-night-" + date]
            let state = pending ? "pending" : "selected"
            XCTAssertTrue(cell.label.contains("Today") && cell.label.contains("Overnight with Patrick"), cell.label)
            XCTAssertTrue(cell.label.contains(pending ? "Tuesday, November 24, 2026" : "Saturday, November 28, 2026"), cell.label)
            let neighbors = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'swap-night-' AND label CONTAINS[c] 'Today'"))
            XCTAssertEqual(neighbors.count, 1)
            if pending {
                XCTAssertFalse(cell.isSelected)
            } else {
                XCTAssertEqual(cell.value as? String, "Available")
                cell.tap()
                XCTAssertTrue(cell.isSelected)
                // Capture the resting ink and outline after the native button release.
                try await Task.sleep(for: .milliseconds(500))
            }
            captureToday("picker-" + state + "-" + theme.lowercased(), in: app)
            if pending {
                cell.tap()
                XCTAssertEqual(app.staticTexts["swap-month-inspection-reason"].label, "A swap is pending for this night.")
                XCTAssertEqual(app.staticTexts["swap-selected-count"].label, "0 cover nights selected")
                XCTAssertFalse(cell.isSelected)
                app.buttons["swap-unavailable-dismiss"].tap()
            }
            if #available(iOS 27, *) {
                let service = XCUIDevice.shared.voiceOverService
                let wasEnabled = service.isEnabled
                defer {
                    app.terminate()
                    if !wasEnabled { try? service.disable() }
                }
                if !wasEnabled { try service.enable() }
                cell.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.6)).tap()
                let speech = try service.currentSpeech().utterance.lowercased()
                for phrase in ["today", "patrick", state, pending ? "november 24" : "november 28"] {
                    XCTAssertTrue(speech.contains(phrase), speech)
                }
            } else {
                app.terminate()
            }
        }
    }

    func testUnavailableFeedbackOverlaysBothPickersWithoutMovingTheDraft() {
        continueAfterFailure = false
        let app = openReferenceMonthPicker()
        let count = app.staticTexts["swap-selected-count"]
        let done = app.buttons["swap-picker-done"]
        let title = app.staticTexts["swap-month-inspection-date"]
        let reason = app.staticTexts["swap-month-inspection-reason"]
        let dismiss = app.buttons["swap-unavailable-dismiss"]
        let pending = app.buttons["swap-night-2026-11-24"]
        let wrong = app.buttons["swap-night-2026-11-29"]
        let offered = app.buttons["swap-night-2026-11-27"]
        for day in [23, 27, 28] { app.buttons["swap-night-2026-11-" + String(day)].tap() }
        let chip = app.buttons["swap-chip-2026-11-27"]
        let controls = [app.staticTexts["swap-month-title"], wrong, pending, count, chip, done]
        let originalFrames = controls.map(\.frame)
        let unavailableValue = wrong.value as? String
        let request = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'swap-inspected-request-'")).firstMatch

        wrong.tap()
        XCTAssertEqual(title.label, "Nov 29 unavailable")
        XCTAssertEqual(reason.label, "All 4 children are with Alexis.")
        capture("cover-unavailable-caregiver", in: app)
        XCTAssertFalse(request.exists)
        XCTAssertEqual(wrong.value as? String, unavailableValue)
        XCTAssertFalse(wrong.isSelected)
        XCTAssertEqual(controls.map(\.frame), originalFrames)
        XCTAssertEqual(count.label, "3 cover nights selected")
        XCTAssertTrue(chip.isHittable && done.isHittable && done.isEnabled)

        pending.tap()
        XCTAssertEqual(title.label, "Nov 24 unavailable")
        XCTAssertEqual(reason.label, "A swap is pending for this night.")
        capture("cover-unavailable-pending", in: app)
        XCTAssertTrue(request.isHittable)
        XCTAssertTrue(dismiss.isHittable)
        XCTAssertEqual(dismiss.label, "Dismiss")
        XCTAssertLessThan(request.frame.maxY, done.frame.minY)
        dismiss.tap()
        XCTAssertFalse(title.exists)
        XCTAssertTrue(offered.isSelected)
        wrong.tap()
        done.tap()
        XCTAssertEqual(app.staticTexts["swap-picker-title"].label, "Nights for Patrick")
        XCTAssertFalse(title.exists)

        app.buttons["swap-night-2026-11-25"].tap()
        offered.tap()
        XCTAssertEqual(reason.label, "All 4 children are with Patrick.")
        XCTAssertEqual(count.label, "1 return night selected")
        XCTAssertEqual(app.staticTexts["swap-cover-count"].label, "Alexis would cover 3 nights.")
        pending.tap()
        XCTAssertEqual(reason.label, "A swap is pending for this night.")
        request.tap()
        XCTAssertEqual(app.staticTexts["schedule-request-status"].label, "Waiting for Alexis")
        app.buttons["schedule-request-back"].tap()
        XCTAssertEqual(app.staticTexts["swap-month-title"].label, "November 2026")
        XCTAssertEqual(count.label, "1 return night selected")
        XCTAssertTrue(app.buttons["swap-chip-2026-11-25"].exists)
        XCTAssertFalse(title.exists)
        pending.tap()
        XCTAssertTrue(request.isHittable)
        done.tap()
        XCTAssertEqual(app.staticTexts["swap-review-headline"].label, "3 nights for 1 night")
        compareSubmittedReview("unavailable date feedback three for one", cover: ["2026-11-23", "2026-11-27", "2026-11-28"],
                               returns: ["2026-11-25"], in: app)
    }

    @MainActor
    func testBlockedTapsRenewTheBannerUntilExpiryOrAnEligibleTap() async throws {
        continueAfterFailure = false
        let app = openReferenceMonthPicker()
        let blocked = app.buttons["swap-night-2026-11-24"]
        let wrong = app.buttons["swap-night-2026-11-29"]
        let title = app.staticTexts["swap-month-inspection-date"]
        let count = app.staticTexts["swap-selected-count"]
        blocked.tap()
        wrong.tap()
        XCTAssertEqual(title.label, "Nov 29 unavailable")
        try await Task.sleep(for: .milliseconds(1500))
        wrong.tap()
        try await Task.sleep(for: .milliseconds(1500))
        XCTAssertEqual(title.label, "Nov 29 unavailable")
        XCTAssertTrue(title.waitForNonExistence(timeout: 2.5))
        XCTAssertEqual(count.label, "0 cover nights selected")
        XCTAssertFalse(app.buttons["swap-picker-done"].isEnabled)

        blocked.tap()
        let eligible = app.buttons["swap-night-2026-11-23"]
        XCTAssertTrue(title.exists)
        eligible.tap()
        XCTAssertTrue(eligible.isSelected)
        XCTAssertFalse(title.exists)
        XCTAssertEqual(count.label, "1 cover night selected")
        XCTAssertTrue(app.buttons["swap-picker-done"].isEnabled)
    }

    func testUnscheduledChildBannerOnCoverAndReturnNights() {
        continueAfterFailure = false
        let app = openReferenceMonthPicker(child: "Everett")
        let grid = app.scrollViews["swap-month-content"]
        let reason = app.staticTexts["swap-month-inspection-reason"]
        let count = app.staticTexts["swap-selected-count"]
        app.buttons["swap-night-2026-11-23"].tap()
        for leg in ["cover", "return"] {
            grid.buttons["Previous month"].tap()
            let unscheduled = app.buttons["swap-night-2026-10-01"]
            XCTAssertTrue(unscheduled.label.contains("Unscheduled"))
            unscheduled.tap()
            XCTAssertEqual(app.staticTexts["swap-month-inspection-date"].label, "Oct 1 unavailable")
            XCTAssertEqual(reason.label, "No overnight is scheduled for Everett.")
            XCTAssertFalse(unscheduled.isSelected)
            XCTAssertEqual(count.label, "1 " + leg + " night selected")
            grid.buttons["Next month"].tap()
            XCTAssertFalse(reason.exists)
            if leg == "cover" {
                app.buttons["swap-picker-done"].tap()
                app.buttons["swap-night-2026-11-25"].tap()
            }
        }
    }

    func testReferenceMonthCoverReturnReviewAndPendingRequest() {
        continueAfterFailure = false
        let app = openReferenceMonthPicker()
        let done = app.buttons["swap-picker-done"]
        let count = app.staticTexts["swap-selected-count"]
        let inspection = app.staticTexts["swap-month-inspection-reason"]
        let cover = ["2026-11-23", "2026-11-27", "2026-11-28"]
        let returns = ["2026-11-25", "2026-11-26", "2026-11-29"]
        XCTAssertEqual(app.staticTexts["swap-picker-title"].label, "Nights for Alexis")
        XCTAssertTrue(app.staticTexts["Select from Patrick’s nights."].exists)
        XCTAssertEqual(app.staticTexts["swap-picker-children"].label, "For Everett, Elijah, Jordon, and Julio")
        XCTAssertEqual(app.staticTexts["swap-month-title"].label, "November 2026")
        XCTAssertEqual(count.label, "0 cover nights selected")
        XCTAssertEqual(done.label, "Choose return nights")
        XCTAssertFalse(done.isEnabled || inspection.exists)
        for key in cover {
            let cell = app.buttons["swap-night-" + key]
            XCTAssertTrue(cell.label.contains("Overnight with Patrick"))
            XCTAssertEqual(cell.value as? String, "Available")
            XCTAssertFalse(cell.isSelected)
        }
        let past = app.buttons["swap-night-2026-11-20"]
        XCTAssertTrue(past.label.contains("Overnight with Alexis"))
        XCTAssertTrue((past.value as? String)?.contains("approved") == true)
        capture("01-empty-cover-nights", in: app)

        let blocked = app.buttons["swap-night-2026-11-24"]
        XCTAssertTrue(blocked.isHittable && blocked.isEnabled)
        blocked.tap()
        XCTAssertEqual(inspection.label, "A swap is pending for this night.")
        XCTAssertEqual(app.staticTexts["swap-month-inspection-date"].label, "Nov 24 unavailable")
        XCTAssertEqual(count.label, "0 cover nights selected")
        XCTAssertFalse(blocked.isSelected || done.isEnabled)
        let request = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'swap-inspected-request-'")).firstMatch
        XCTAssertTrue(request.isHittable)
        XCTAssertTrue(count.isHittable)
        XCTAssertLessThanOrEqual(count.frame.maxY, done.frame.minY)
        capture("04-blocked-night", in: app)
        blocked.tap()
        request.tap()
        XCTAssertEqual(app.staticTexts["schedule-request-status"].label, "Waiting for Alexis")
        app.buttons["schedule-request-back"].tap()
        XCTAssertEqual(app.staticTexts["swap-month-title"].label, "November 2026")
        XCTAssertFalse(done.isEnabled)

        for key in cover {
            let cell = app.buttons["swap-night-" + key]
            cell.tap()
            XCTAssertTrue(cell.isSelected)
        }
        XCTAssertFalse(inspection.exists)
        XCTAssertEqual(count.label, "3 cover nights selected")
        for key in cover { XCTAssertTrue(app.buttons["swap-chip-" + key].exists) }
        XCTAssertTrue(done.isEnabled)
        capture("02-selected-cover-nights", in: app)
        done.tap()
        XCTAssertEqual(app.staticTexts["swap-picker-title"].label, "Nights for Patrick")
        XCTAssertTrue(app.staticTexts["Select from Alexis’s nights."].exists)
        XCTAssertEqual(done.label, "Review swap")
        XCTAssertFalse(done.isEnabled)
        XCTAssertTrue((blocked.value as? String)?.contains("pending") == true)
        for key in returns {
            let cell = app.buttons["swap-night-" + key]
            XCTAssertTrue(cell.label.contains("Overnight with Alexis"))
            cell.tap()
            XCTAssertTrue(cell.isSelected)
        }
        XCTAssertEqual(count.label, "3 return nights selected")
        XCTAssertEqual(app.staticTexts["swap-cover-count"].label, "Alexis would cover 3 nights.")
        for key in returns { XCTAssertTrue(app.buttons["swap-chip-" + key].exists) }
        XCTAssertTrue(done.isEnabled)
        capture("03-selected-return-nights", in: app)
        done.tap()
        XCTAssertTrue(app.navigationBars["Review swap"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["swap-review-headline"].label, "3 nights for 3 nights")
        capture("05-reference-review-swap", in: app)
        verifySwapReviewChanges(cover: cover, returns: returns, in: app)
        app.buttons["swap-selection-back"].tap()
        XCTAssertEqual(count.label, "3 return nights selected")
        XCTAssertTrue(returns.allSatisfy { app.buttons["swap-night-" + $0].isSelected })
        done.tap()
        app.buttons["swap-review-send"].tap()
        XCTAssertTrue(app.navigationBars["Review swap"].waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.buttons["calendar-day-2026-11-23"].isSelected)
        let agreed = app.buttons["calendar-day-2026-11-28"]
        XCTAssertTrue(agreed.label.contains("Patrick"))
        app.openHomeTab()
        let pending = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'home-request-' AND label CONTAINS '6 days'"))
        XCTAssertTrue(pending.firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(pending.count, 1)
        let id = pending.firstMatch.identifier
        app.terminate()
        app.launchEnvironment["TW_TEST_SWAP_RECIPIENT"] = "1"
        app.launchCalendar()
        app.openHomeTab()
        let row = app.buttons[id]
        bringIntoView(row, in: app)
        row.tap()
        let accept = app.buttons["schedule-request-approve"]
        XCTAssertTrue(accept.isEnabled)
        accept.tap()
        let confirmations = app.staticTexts.matching(identifier: "swap-accepted-confirmation")
        let showsOneConfirmation = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in confirmations.count == 1 }, object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [showsOneConfirmation], timeout: 5), .completed)
        XCTAssertFalse(app.buttons[id].exists)
        app.tabBars.buttons["Calendar"].tap()
        let accepted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS 'Alexis'"), object: agreed)
        XCTAssertEqual(XCTWaiter.wait(for: [accepted], timeout: 8), .completed)
    }

    func testReferenceCalendarExchangeAfterSubmission() {
        continueAfterFailure = false
        let app = openReferenceMonthPicker()
        let cover = ["2026-11-23", "2026-11-27", "2026-11-28"]
        let returns = ["2026-11-25", "2026-11-26", "2026-11-29"]
        for dates in [cover, returns] {
            for key in dates { app.buttons["swap-night-" + key].tap() }
            app.buttons["swap-picker-done"].tap()
        }
        compareSubmittedReview("reference month three for three", cover: cover, returns: returns, in: app)
    }

    func testReferenceReturnFirstAsAlexisFromStayDetails() {
        continueAfterFailure = false
        let app = openReferenceMonthPicker(asAlexis: true, returnFirst: true, fromStay: true)
        let done = app.buttons["swap-picker-done"]
        XCTAssertEqual(app.staticTexts["swap-picker-title"].label, "Nights for Alexis")
        XCTAssertTrue(app.staticTexts["Select from Patrick’s nights."].exists)
        XCTAssertEqual(done.label, "Choose cover nights")
        let patrickNight = app.buttons["swap-night-2026-11-23"]
        XCTAssertEqual(patrickNight.value as? String, "Available")
        patrickNight.tap()
        done.tap()
        XCTAssertEqual(app.staticTexts["swap-picker-title"].label, "Nights for Patrick")
        XCTAssertTrue(app.staticTexts["Select from Alexis’s nights."].exists)
        let alexisNight = app.buttons["swap-night-2026-11-25"]
        XCTAssertEqual(alexisNight.value as? String, "Available")
        alexisNight.tap()
        XCTAssertEqual(done.label, "Review swap")
        done.tap()
        XCTAssertEqual(app.staticTexts["swap-review-headline"].label, "1 night for 1 night")
        XCTAssertEqual(app.buttons["swap-review-send"].label, "Send request to Patrick")
        let rows = expandSwapReview(in: app)
        XCTAssertTrue(rows["swap-review-2026-11-23"].firstMatch.label.contains("Current plan: Patrick. Proposed: Alexis"))
        XCTAssertTrue(rows["swap-review-2026-11-25"].firstMatch.label.contains("Current plan: Alexis. Proposed: Patrick"))
    }

    func testBothParentsCanStartWithTheOtherPickerOrder() {
        for asAlexis in [false, true] {
            let app = openReferenceMonthPicker(asAlexis: asAlexis, returnFirst: !asAlexis)
            let done = app.buttons["swap-picker-done"]
            let title = app.staticTexts["swap-picker-title"]
            XCTAssertEqual(title.label, "Nights for Patrick")
            XCTAssertTrue(app.staticTexts["Select from Alexis’s nights."].exists)
            XCTAssertEqual(done.label, asAlexis ? "Choose return nights" : "Choose cover nights")
            let alexisNight = app.buttons["swap-night-2026-11-25"]
            XCTAssertTrue(alexisNight.label.contains("Overnight with Alexis"))
            XCTAssertEqual(alexisNight.value as? String, "Available")
            alexisNight.tap()
            done.tap()
            XCTAssertEqual(title.label, "Nights for Alexis")
            XCTAssertTrue(app.staticTexts["Select from Patrick’s nights."].exists)
            let patrickNight = app.buttons["swap-night-2026-11-23"]
            XCTAssertTrue(patrickNight.label.contains("Overnight with Patrick"))
            XCTAssertEqual(patrickNight.value as? String, "Available")
            patrickNight.tap()
            done.tap()
            XCTAssertEqual(app.staticTexts["swap-review-headline"].label, "1 night for 1 night")
            XCTAssertEqual(app.buttons["swap-review-send"].label, asAlexis ? "Send request to Patrick" : "Send request to Alexis")
            let sender = asAlexis ? "Alexis" : "Patrick"
            compareSubmittedReview("alternate picker order one for one by " + sender,
                                   cover: [asAlexis ? "2026-11-25" : "2026-11-23"],
                                   returns: [asAlexis ? "2026-11-23" : "2026-11-25"], in: app,
                                   sender: sender, recipient: asAlexis ? "Patrick" : "Alexis")
            app.terminate()
        }
    }

    func testMonthPickerRechecksReservationWhenReceiptReturns() {
        continueAfterFailure = false
        let app = openReferenceMonthPicker()
        let count = app.staticTexts["swap-selected-count"]
        let first = app.buttons["swap-night-2026-11-23"]
        let blocked = app.buttons["swap-night-2026-11-24"]
        first.tap()
        let month = app.scrollViews["swap-month-content"]
        month.buttons["Previous month"].tap()
        let unscheduled = app.buttons["swap-night-2026-10-01"]
        XCTAssertTrue(unscheduled.label.contains("Unscheduled"))
        unscheduled.tap()
        let reason = app.staticTexts["swap-month-inspection-reason"].label
        XCTAssertTrue(reason.contains("No overnight is scheduled") && reason.contains("Everett"), reason)
        XCTAssertEqual(count.label, "1 cover night selected")
        month.buttons["Next month"].tap()
        XCTAssertTrue(first.isSelected)
        blocked.tap()
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'swap-inspected-request-'")).firstMatch.tap()
        app.buttons["schedule-request-withdraw"].tap()
        app.alerts.buttons["Withdraw request"].tap()
        XCTAssertTrue(app.staticTexts["request-withdrawn-confirmation"].waitForExistence(timeout: 5))
        XCTAssertTrue(first.isSelected)
        XCTAssertEqual(count.label, "1 cover night selected")
        XCTAssertEqual(app.staticTexts["swap-month-title"].label, "November 2026")
        XCTAssertEqual(blocked.value as? String, "Available")
        blocked.tap()
        XCTAssertTrue(blocked.isSelected)
        XCTAssertEqual(count.label, "2 cover nights selected")
    }
}
