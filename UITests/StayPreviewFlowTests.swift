import XCTest

@MainActor
final class StayPreviewFlowTests: XCTestCase {
    private func launch(_ id: String, size: UIContentSizeCategory = .large, appearance: String? = nil) throws -> XCUIApplication {
        continueAfterFailure = false
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "StayPreviewScenarios", withExtension: "json"))
        let cases = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
        let scenario = try XCTUnwrap(cases.first { $0["id"] as? String == id })
        let asOf = try XCTUnwrap(scenario["asOf"] as? String)
        let family = UUID()
        let app = XCUIApplication()
        app.launchEnvironment = [
            "TW_TEST_RUN": family.uuidString, "TW_TEST_JOINED_FAMILY": "1",
            "TW_TEST_SIBLING_STAY": "weekly-agenda", "TW_TEST_SKIP_SETUP": "1",
            "TW_TEST_CALENDAR_NOW": asOf + "T18:00:00Z",
            "TW_TEST_STAY_PREVIEW": String(decoding: try JSONSerialization.data(withJSONObject: scenario), as: UTF8.self)
        ]
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", size.rawValue]
        for suffix: UInt8 in [1, 3] {
            var bytes = family.uuid
            bytes.15 ^= suffix
            let key = "-appearance." + UUID(uuid: bytes).uuidString.lowercased()
            app.launchArguments += [key + ".mode", appearance ?? (scenario["theme"] as? String == "light" ? "Light" : "Dark"),
                                    key + ".dark", scenario["accent"] as? String ?? "ember", key + ".light", "plum"]
        }
        app.launch()
        XCTAssertTrue(app.buttons["home-view-all-requests"].waitForExistence(timeout: 10))
        return app
    }

    private func element(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func tap(_ row: XCUIElement, app: XCUIApplication) {
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        for _ in 0..<6 where !row.isHittable { app.swipeUp() }
        XCTAssertTrue(row.isHittable, row.identifier)
        row.tap()
    }

    private func text(_ element: XCUIElement) -> String {
        (element.label + " " + (element.value as? String ?? ""))
            .replacingOccurrences(of: "\u{202F}", with: " ")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    private func assertStay(_ app: XCUIApplication, _ current: String, next: String?) {
        let owner = element("calendar-stay-child", in: app)
        XCTAssertTrue(owner.waitForExistence(timeout: 5))
        XCTAssertTrue(text(owner).contains(current), text(owner))
        if let next {
            let following = element("calendar-stay-next", in: app)
            XCTAssertTrue(following.exists)
            XCTAssertTrue(text(following).contains(next), text(following))
        } else {
            XCTAssertTrue(app.staticTexts["No next stay scheduled"].exists)
        }
    }

    private func capture(_ title: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        attachment.name = title
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func openDay(_ key: String, app: XCUIApplication, advanceMonth: Bool = false) {
        app.tabBars.buttons["Calendar"].tap()
        tap(app.buttons["calendar-mode-month"], app: app)
        if advanceMonth { tap(app.buttons["Next month"], app: app) }
        tap(app.buttons["calendar-day-" + key], app: app)
    }

    private func assertPickup(_ date: String, in app: XCUIApplication, terms: [String]) {
        let pickup = element("stay-pickup-" + date, in: app)
        XCTAssertTrue(pickup.waitForExistence(timeout: 5))
        let description = text(pickup)
        var remaining = description[...]
        for term in terms {
            guard let match = remaining.range(of: term) else {
                XCTFail("Expected “" + term + "” in reading order in “" + description + "”")
                return
            }
            remaining = remaining[match.upperBound...]
        }
    }

    func testDayDetailsShowsReceivingStayAndPickupForSelectedChild() throws {
        let app = try launch("day-refinement")
        openDay("2026-12-01", app: app, advanceMonth: true)
        let picker = app.segmentedControls["calendar-stay-child-picker"]
        tap(picker.buttons["Everett"], app: app)
        XCTAssertEqual(app.staticTexts["calendar-day-title"].label, "Tuesday, December 1, 2026")
        let strip = element("calendar-stay-dates", in: app)
        XCTAssertTrue(text(strip).contains("Selected date: Tuesday, December 1"), text(strip))
        assertStay(app, "With Alexis, 2 nights", next: "With Patrick next, 3 nights")
        assertPickup("2026-12-02", in: app, terms: ["Wednesday, December 2", "9:00 AM", "No one assigned to pick up"])
        XCTAssertFalse(text(element("calendar-stay-child", in: app)).contains("For Everett"))
        capture("DayDetails-Everett-dark-390pt", in: app)

        tap(picker.buttons["Elijah"], app: app)
        XCTAssertTrue(text(strip).contains("Selected date: Tuesday, December 1"), text(strip))
        assertStay(app, "With Patrick, 3 nights", next: "With Alexis next, 1 night")
        assertPickup("2026-12-02", in: app, terms: ["Wednesday, December 2", "10:30 AM", "Patrick drops off"])
        capture("DayDetails-Elijah-drop-off", in: app)
        tap(app.dayAdjustment(), app: app)
        XCTAssertTrue(app.navigationBars["Adjust schedule"].waitForExistence(timeout: 5))
    }

    func testDayDetailsEndsWithEventsAndKeepsTuesdayHandoffInWeek() throws {
        let app = try launch("day-single-pickup")
        openDay("2026-12-01", app: app)
        let picker = app.segmentedControls["calendar-stay-child-picker"]
        let pickups = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'stay-pickup-'"))
        let events = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-event-'"))
        let footerRows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-handoff-'"))
        for (child, pickup, weekday) in [("Everett", "2026-12-02", "Wednesday, December 2"),
                                         ("Elijah", "2026-12-03", "Thursday, December 3")] {
            tap(picker.buttons[child], app: app)
            XCTAssertEqual(app.staticTexts["calendar-day-title"].label, "Tuesday, December 1, 2026")
            XCTAssertTrue(text(element("calendar-stay-dates", in: app)).contains("Selected date: Tuesday, December 1"))
            assertStay(app, "With Alexis, 2 nights", next: "With Patrick next, 3 nights")
            assertPickup(pickup, in: app, terms: [weekday, "9:00 AM", "No one assigned to pick up"])
            XCTAssertEqual(pickups.count, 1)
            XCTAssertEqual(events.count, 2)
            XCTAssertEqual(footerRows.count, 0)
            XCTAssertFalse(app.staticTexts["Scheduled handoff"].exists)
            capture("DayDetails-" + child + "-single-pickup-390pt", in: app)
        }
        for title in ["New event", "Test"] {
            tap(events.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch, app: app)
            XCTAssertEqual(app.textFields["Event title"].value as? String, title)
            tap(app.buttons["calendar-event-back"], app: app)
            XCTAssertTrue(picker.buttons["Elijah"].isSelected)
            XCTAssertTrue(element("stay-pickup-2026-12-03", in: app).exists)
        }
        let transfers = app.weekHandoffs(on: "2026-12-01")
        XCTAssertEqual(transfers.count, 1)
        let transfer = text(transfers.firstMatch)
        for term in ["9:00 AM", "Alexis", "Elijah"] { XCTAssertTrue(transfer.contains(term), transfer) }
        app.openWeeklyHandoff(on: "2026-12-01")
        tap(app.buttons["calendar-stay-adjust"], app: app)
        tap(app.buttons["Pickup/drop-off"], app: app)
        let tuesday = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'handoff-choice-' AND label CONTAINS 'Dec 1'")).firstMatch
        tap(tuesday, app: app)
        XCTAssertTrue(text(element("handoff-summary", in: app)).contains("Alexis picks up from Patrick"))
        XCTAssertTrue(text(app.buttons["handoff-field-date"]).contains("Dec 1"))
        XCTAssertTrue(text(app.buttons["handoff-field-time"]).contains("9:00"))
        XCTAssertTrue(text(element("handoff-children", in: app)).contains("Elijah"))
    }

    func testDayDetailsPickupAssigneeDiffersFromNextCaregiver() throws {
        let app = try launch("day-assigned-pickup")
        app.tabBars.buttons["Calendar"].tap()
        tap(app.buttons["calendar-mode-week"], app: app)
        tap(app.buttons["week-date-2026-12-01"], app: app)
        assertStay(app, "With Alexis, 2 nights", next: "With Patrick next, 3 nights")
        assertPickup("2026-12-02", in: app, terms: ["Wednesday, December 2", "9:00 AM", "Alexis picks up"])
        capture("DayDetails-assigned-pickup", in: app)
    }

    func testDayDetailsPreservesUnscheduledStates() throws {
        let rotationOnly = try launch("04")
        openDay("2026-11-29", app: rotationOnly)
        XCTAssertTrue(rotationOnly.staticTexts["Starts Mon, Nov 30"].exists)
        XCTAssertFalse(element("stay-pickup-2026-11-30", in: rotationOnly).exists)
        capture("DayDetails-rotation-only", in: rotationOnly)
        rotationOnly.terminate()
        let finite = try launch("05")
        openDay("2026-11-29", app: finite)
        assertStay(finite, "With Patrick, 2 nights", next: nil)
        capture("DayDetails-no-following-stay", in: finite)
    }

    func testDayDetailsAtAccessibilitySize() throws {
        let app = try launch("day-refinement", size: .accessibilityLarge, appearance: "Light")
        openDay("2026-12-01", app: app, advanceMonth: true)
        assertStay(app, "With Alexis, 2 nights", next: "With Patrick next, 3 nights")
        let details = app.scrollViews["calendar-day-content"]
        let adjust = app.dayAdjustment()
        for _ in 0..<6 where !adjust.isHittable { details.swipeUp() }
        assertPickup("2026-12-02", in: app, terms: ["Wednesday, December 2", "9:00 AM", "No one assigned to pick up"])
        capture("DayDetails-Everett-light-large-text", in: app)
        tap(adjust, app: app)
        XCTAssertTrue(app.navigationBars["Adjust schedule"].waitForExistence(timeout: 5))
    }

    #if compiler(>=6.4)
    func testDayDetailsSpeaksNextStayBeforePickup() throws {
        guard #available(iOS 27, *) else { throw XCTSkip("VoiceOver automation requires iOS 27.") }
        let voice = XCUIDevice.shared.voiceOverService
        let initiallyEnabled = voice.isEnabled
        addTeardownBlock { @MainActor in
            if initiallyEnabled && !voice.isEnabled { try voice.enable() }
            if !initiallyEnabled && voice.isEnabled { try voice.disable() }
        }
        if initiallyEnabled { try voice.disable() }
        let app = try launch("day-refinement")
        openDay("2026-12-01", app: app, advanceMonth: true)
        try voice.enable()
        let next = element("calendar-stay-next", in: app)
        next.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5)).tap()
        let parent = try voice.currentSpeech().utterance.lowercased()
        XCTAssertTrue(parent.contains("with patrick next") && parent.contains("3 nights"), parent)
        let pickup = try voice.moveForward().utterance.lowercased()
        XCTAssertTrue(pickup.contains("wednesday") && pickup.contains("december 2") &&
                      pickup.contains("9:00") && pickup.contains("no one assigned to pick up"), pickup)
    }
    #endif

    func testSharedStayAndEffectiveChangesFromDay() throws {
        let scenarios = [("01", "With Patrick, 2 nights", "With Alexis next, 2 nights"),
                         ("07", "With Patrick, 2 nights", "With Alexis next, 2 nights"),
                         ("12", "With Patrick, 2 nights", "With Alexis next, 2 nights"),
                         ("13", "With Patrick, 3 nights", "With Alexis next, 1 night")]
        for (id, current, next) in scenarios {
            let app = try launch(id)

            if id == "01" {
                tap(app.buttons["home-week-disclosure"], app: app)
                let pickup = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'home-pickup-'")).firstMatch
                XCTAssertTrue(text(pickup).contains("Monday, November 30, 2026, 3:30 PM, To Alexis, For Everett & Elijah"), text(pickup))
            }
            if id == "12" {
                let request = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'home-request-'")).firstMatch
                tap(request, app: app)
                tap(app.buttons["schedule-request-close"], app: app)
            }
            openDay("2026-11-29", app: app)
            assertStay(app, current, next: next)
            if id == "01" {
                assertPickup("2026-11-30", in: app, terms: ["Monday, November 30", "3:30 PM", "Alexis picks up"])
            }
            XCTAssertTrue(text(element("calendar-stay-child", in: app)).contains("For Everett and Elijah"))
            if id == "07" {
                for (child, clock) in [("Everett", "3:30"), ("Elijah", "5:00")] {
                    let pickup = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'stay-pickup-' AND label CONTAINS %@ AND label CONTAINS %@ AND label CONTAINS %@", "Alexis picks up", child, clock))
                    XCTAssertEqual(pickup.count, 1)
                }
            }
            capture("Day-" + id, in: app)
            tap(app.dayAdjustment(), app: app)
            XCTAssertTrue(app.navigationBars["Adjust schedule"].waitForExistence(timeout: 5))
            app.terminate()
        }
    }

    func testDayTransportVariants() throws {
        for id in ["02", "03", "04", "05", "06", "16", "17"] {
            let app = try launch(id)
            openDay("2026-11-29", app: app)
            assertStay(app, id == "06" ? "With Alexis, 1 night" : "With Patrick, 2 nights",
                       next: id == "05" ? nil : (id == "06" ? "With Patrick next, 1 night" : "With Alexis next, 2 nights"))
            if id == "16" { XCTAssertTrue(app.staticTexts["Pickup not set for Elijah"].exists) }
            if id == "06" { capture("Day-06-Light", in: app) }
            tap(app.buttons["calendar-day-close"], app: app)
            XCTAssertTrue(app.tabBars.buttons["Calendar"].isSelected)
            app.terminate()
        }
    }

    func testDayYearGapAndUnknownEnd() throws {
        for (id, current, next) in [("09", "With Patrick, 10 nights", "With Alexis next, 4 nights"),
                                   ("10", "With Patrick, 2 nights", "With Alexis next, 2 nights"),
                                   ("11", "With Patrick, 2 nights", "With Alexis next")] {
            let app = try launch(id)
            openDay(id == "09" ? "2026-12-27" : "2026-11-29", app: app)
            assertStay(app, current, next: next)
            capture("Day-" + id, in: app)
            app.terminate()
        }
    }

    func testSiblingsFromMonthAndWeek() throws {
        let app = try launch("08")
        openDay("2026-11-29", app: app)
        let selector = app.segmentedControls["calendar-stay-child-picker"]
        XCTAssertTrue(selector.waitForExistence(timeout: 5))
        let strip = element("calendar-stay-dates", in: app)
        selector.buttons["Everett"].tap()
        assertStay(app, "With Patrick, 2 nights", next: "With Alexis next, 2 nights")
        XCTAssertTrue(text(strip).contains("Selected date: Sunday, November 29"), text(strip))
        capture("Month-08a-Everett", in: app)
        selector.buttons["Elijah"].tap()
        assertStay(app, "With Alexis, 2 nights", next: "With Patrick next, 2 nights")
        XCTAssertTrue(text(strip).contains("Selected date: Sunday, November 29"), text(strip))
        capture("Month-08b-Elijah", in: app)
        tap(app.buttons["calendar-day-close"], app: app)
        tap(app.buttons["calendar-mode-week"], app: app)
        tap(app.buttons["week-date-2026-11-30"], app: app)
        XCTAssertTrue(text(strip).contains("Selected date: Monday, November 30"), text(strip))
        capture("Week-selected-Nov-30", in: app)
        tap(app.buttons["calendar-day-close"], app: app)
        XCTAssertTrue(app.buttons["week-date-2026-11-30"].isSelected)
    }

    func testWeeklyOvernightRowAndStripOpenTheSameDay() throws {
        let app = try launch("04")
        app.tabBars.buttons["Calendar"].tap()
        tap(app.buttons["calendar-mode-week"], app: app)
        let keys = ["2026-11-29", "2026-11-30", "2026-12-01", "2026-12-02", "2026-12-03", "2026-12-04", "2026-12-05"]
        let headers = keys.map { app.buttons["week-heading-" + $0] }
        XCTAssertTrue(headers[0].waitForExistence(timeout: 4))
        let positions = headers.map { $0.frame.minY }
        let visible = headers.map { $0.isHittable }
        let title = app.staticTexts["calendar-day-title"]
        let strip = element("calendar-stay-dates", in: app)
        let sunday = headers[0]
        let tuesday = headers[2]
        XCTAssertEqual(sunday.value as? String, "Patrick’s night")
        XCTAssertEqual(tuesday.value as? String, "Alexis’s night")

        func tapOvernight(_ header: XCUIElement, marker: Bool = false) {
            let night = header.staticTexts[header.value as? String ?? ""]
            let date = header.staticTexts.firstMatch
            XCTAssertTrue(night.exists)
            XCTAssertGreaterThan(night.frame.minY, date.frame.maxY)
            let x = marker ? header.frame.minX + 4.5 : night.frame.midX
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: x, dy: night.frame.midY)).tap()
        }
        func checkDay(_ date: String, caregiver: String, children: String) {
            XCTAssertTrue(title.waitForExistence(timeout: 5))
            XCTAssertEqual(title.label, date)
            XCTAssertTrue(text(strip).contains("Selected date: " + date), text(strip))
            XCTAssertEqual(app.dayStayHeadings.firstMatch.label, "With " + caregiver + ", 2 nights")
            XCTAssertEqual(app.dayStayHeadings.firstMatch.value as? String, "For " + children)
            XCTAssertTrue(element("calendar-stay-next", in: app).exists)
            XCTAssertTrue(app.dayAdjustment().exists)
            XCTAssertTrue(app.buttons["calendar-day-add-event"].exists)
            XCTAssertFalse(app.navigationBars["Stay details"].exists)
        }
        func closeToWeek(_ key: String) {
            app.buttons["calendar-day-close"].tap()
            XCTAssertFalse(title.exists)
            XCTAssertTrue(app.buttons["calendar-mode-week"].isSelected)
            XCTAssertTrue(app.buttons["week-date-" + key].isSelected)
            XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'week-heading-'")).count, 7)
            for index in headers.indices {
                XCTAssertEqual(headers[index].isHittable, visible[index])
                XCTAssertEqual(headers[index].frame.minY, positions[index], accuracy: 1)
            }
        }

        tapOvernight(sunday)
        checkDay("Sunday, November 29, 2026", caregiver: "Patrick", children: "Everett and Elijah")
        capture("Sunday-29-from-Patrick-label", in: app)
        closeToWeek(keys[0])

        let picker = app.buttons["calendar-child-picker"]
        tap(picker, app: app)
        app.buttons["Everett"].tap()
        let december1 = "Tuesday, December 1, 2026"
        tapOvernight(tuesday)
        checkDay(december1, caregiver: "Alexis", children: "Everett")
        XCTAssertTrue(strip.label.contains("Monday, November 30"), strip.label)
        let stayRange = strip.label
        let outlinedDate = strip.value as? String
        capture("Tuesday-1-from-Alexis-label", in: app)
        closeToWeek(keys[2])

        tapOvernight(tuesday, marker: true)
        checkDay(december1, caregiver: "Alexis", children: "Everett")
        closeToWeek(keys[2])
        tap(app.buttons["week-date-" + keys[2]], app: app)
        checkDay(december1, caregiver: "Alexis", children: "Everett")
        XCTAssertEqual(strip.label, stayRange)
        XCTAssertEqual(strip.value as? String, outlinedDate)
        capture("Tuesday-1-from-week-strip", in: app)
        closeToWeek(keys[2])
        XCTAssertEqual(picker.value as? String, "Everett")
    }

    func testPastFutureAndUnassignedDayEvents() throws {
        for (id, day) in [("14", "2026-11-22"), ("15", "2026-12-04"), ("18", "2026-12-01")] {
            let app = try launch(id)
            openDay(day, app: app, advanceMonth: id != "14")
            if id == "14" { assertStay(app, "With Alexis, 2 nights", next: "With Patrick next, 2 nights") }
            if id == "15" { assertStay(app, "With Patrick, 3 nights", next: "With Alexis next, 2 nights") }
            XCTAssertTrue(app.buttons["calendar-day-add-event"].exists)
            if id != "14" {
                let name = id == "15" ? "Karate Practice" : "Dental appointment"
                let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-event-' AND label CONTAINS %@", name)).firstMatch
                XCTAssertTrue(row.exists)
                if id == "18" {
                    XCTAssertFalse(element("calendar-stay-child", in: app).exists)
                    capture("Month-18-Unassigned-event", in: app)
                }
                tap(row, app: app)
                XCTAssertEqual(app.textFields["Event title"].value as? String, name)
                tap(app.buttons["calendar-event-back"], app: app)
                XCTAssertTrue(app.staticTexts["calendar-day-title"].exists)
            }
            app.terminate()
        }
    }

    func testChildTabScopesPickupAndAdjustmentWhenSiblingsShareBothStays() throws {
        let app = try launch("day-child-specific-pickups")
        openDay("2026-12-01", app: app)
        let childMenu = app.buttons["calendar-stay-child-picker"]
        let pickups = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'stay-pickup-'"))
        for (child, time) in [("Everett", "9:00 AM"), ("Avery", "11:00 AM")] {
            tap(childMenu, app: app)
            tap(app.buttons[child], app: app)
            assertStay(app, "With Alexis, 2 nights", next: "With Patrick next, 3 nights")
            XCTAssertEqual(pickups.count, 1)
            assertPickup("2026-12-02", in: app, terms: ["Wednesday, December 2", time, "Patrick picks up"])
            XCTAssertFalse(text(element("calendar-stay-child", in: app)).contains("For "))
        }
        tap(app.dayAdjustment(), app: app)
        XCTAssertTrue(app.navigationBars["Adjust schedule"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["swap-children"].value as? String, "Avery")
    }

    func testClockChangeOnSmallPhoneAtLargeText() throws {
        let app = try launch("19", size: .accessibilityExtraLarge)
        openDay("2027-03-14", app: app)
        assertStay(app, "With Patrick, 2 nights", next: "With Alexis next, 1 night")
        capture("Day-19-March-clock-change", in: app)
        app.scrollViews["calendar-day-content"].swipeUp()
        let pickup = element("stay-pickup-2027-03-15", in: app)
        XCTAssertTrue(pickup.isHittable)
        assertPickup("2027-03-15", in: app, terms: ["Monday, March 15", "7:45 AM", "Alexis picks up"])
        capture("Day-19-Scrolled-pickup", in: app)
        tap(app.dayAdjustment(), app: app)
        XCTAssertTrue(app.navigationBars["Adjust schedule"].waitForExistence(timeout: 5))
    }
}
