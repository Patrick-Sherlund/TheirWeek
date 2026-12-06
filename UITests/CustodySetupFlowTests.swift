import XCTest
import UIKit
import Vision

@MainActor
final class CustodySetupFlowTests: XCTestCase {
    private let names = ["Everett", "Avery", "Riley", "Quinn", "Jordan"]
    private let rotation = "2–2–3"
    private let weekly = "Alternating weeks"
    private var localZoneName: String {
        TimeZone.current.localizedName(for: .generic, locale: .current) ?? TimeZone.current.identifier
    }

    private struct Nights: Equatable {
        let start: String
        let end: String
        let parent: String
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = false
    }

    private func openSchedule(_ children: [String], coParentFirstName: String? = nil, nameParent: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["TW_TEST_RUN"] = UUID().uuidString
        app.launchEnvironment["TW_TEST_DEVICE_WORKSPACE"] = "1"
        app.launch()
        XCTAssertTrue(app.staticTexts["Add your children"].waitForExistence(timeout: 8))
        for (index, child) in children.enumerated() {
            let first = app.textFields["child-first-name"]
            reveal(first, in: app)
            first.tap()
            first.typeText(child + "\n")
            app.textFields["child-last-name"].typeText("Sherlund\n")
            tapButton(index == children.count - 1 ? "Save and continue" : "Add another child", in: app)
        }
        if children.isEmpty { tapButton("Skip for now", in: app) }
        XCTAssertTrue(app.staticTexts["Add a co-parent"].waitForExistence(timeout: 6))
        if let coParentFirstName {
            let givenName = app.textFields["invite-first-name"]
            givenName.tap()
            givenName.typeText(coParentFirstName + "\n")
            app.textFields["invite-last-name"].typeText("Sherlund\n")
            app.textFields["invite-destination"].typeText("alexis@example.com\n")
            tapButton("invite-primary", in: app)
        } else {
            tapButton("Skip for now", in: app)
        }
        if !children.isEmpty {
            let field = app.textFields["schedule-parent-first-name"]
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            if !nameParent { return app }
            field.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
            field.typeText("Patrick\n")
            XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        }
        XCTAssertTrue(app.staticTexts["Custody schedule"].waitForExistence(timeout: 6))
        return app
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<8 where !element.isHittable {
            let scroll = app.scrollViews.firstMatch
            let frame = scroll.exists ? scroll.frame.intersection(app.frame) : app.frame
            let primary = app.buttons["schedule-primary"]
            let keyboard = app.keyboards.firstMatch
            var bottom = frame.maxY - 12
            if keyboard.exists { bottom = min(bottom, keyboard.frame.minY) }
            if primary.exists && primary.frame.maxY <= app.frame.maxY && primary.isHittable {
                bottom = min(bottom, primary.frame.minY - 6)
            }
            let top = frame.minY + 25
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let high = origin.withOffset(CGVector(dx: frame.midX, dy: top + (bottom - top) * 0.15))
            let low = origin.withOffset(CGVector(dx: frame.midX, dy: top + (bottom - top) * 0.83))
            if element.exists && element.frame.midY < (top + bottom) / 2 { high.press(forDuration: 0.08, thenDragTo: low) }
            else { low.press(forDuration: 0.08, thenDragTo: high) }
        }
        XCTAssertTrue(element.isHittable, element.debugDescription)
    }

    private func tapButton(_ label: String, in app: XCUIApplication) {
        let button = app.buttons[label].firstMatch
        XCTAssertTrue(button.exists || button.waitForExistence(timeout: 5), "Missing button \(label)")
        if ["Same schedule", "Separate schedules", "Full cycle"].contains(label) {
            revealFullScheduleControl(button, in: app)
        } else {
            reveal(button, in: app)
        }
        button.tap()
    }

    private func capture(_ name: String, in app: XCUIApplication) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    private func setting(_ id: String, in app: XCUIApplication) -> String {
        let control = app.buttons["schedule-" + id]
        XCTAssertTrue(control.exists || control.waitForExistence(timeout: 4))
        return control.value as? String ?? control.label
    }

    private func pick(_ choice: String, for id: String, in app: XCUIApplication) {
        tapButton("schedule-" + id, in: app)
        tapButton(choice, in: app)
        XCTAssertTrue(setting(id, in: app).contains(choice))
    }

    private func setMondayAnchor(in app: XCUIApplication) throws -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let today = calendar.startOfDay(for: .now)
        let offset = (2 - calendar.component(.weekday, from: today) + 7) % 7
        let upcoming = try XCTUnwrap(calendar.date(byAdding: .day, value: offset, to: today))
        // Stay in the currently displayed month so this exercises day selection on every date of the year.
        let monday = calendar.isDate(today, equalTo: upcoming, toGranularity: .month) ? upcoming :
            try XCTUnwrap(calendar.date(byAdding: .day, value: -7, to: upcoming))
        return selectAnchor(monday, in: app)
    }

    private func selectAnchor(_ date: Date, in app: XCUIApplication) -> String {
        tapButton("schedule-start-date", in: app)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let calendar = Calendar(identifier: .gregorian)
        formatter.calendar = calendar
        formatter.dateFormat = "yyyy-MM-dd"
        let key = formatter.string(from: date)
        let firstDay = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'schedule-start-day-'")).firstMatch
        XCTAssertTrue(firstDay.waitForExistence(timeout: 5))
        guard let current = formatter.date(from: String(firstDay.identifier.suffix(10))),
              let initial = calendar.dateInterval(of: .month, for: current)?.start,
              let target = calendar.dateInterval(of: .month, for: date)?.start,
              let months = calendar.dateComponents([.month], from: initial, to: target).month else {
            XCTFail("Could not determine the start date sheet’s displayed month.")
            return key
        }
        for _ in 0..<abs(months) { tapButton(months < 0 ? "Previous month" : "Next month", in: app) }
        tapButton("schedule-start-day-" + key, in: app)
        tapButton("Done", in: app)
        return key
    }

    private func chooseChild(_ child: String, in app: XCUIApplication) {
        if app.buttons["schedule-child-picker"].exists {
            tapButton("schedule-child-picker", in: app)
            XCTAssertTrue(app.staticTexts["Choose a child"].waitForExistence(timeout: 4))
        }
        tapButton(child, in: app)
    }

    private func dayLabels(in app: XCUIApplication, prefix: String = "schedule-preview-day-") -> [String: String] {
        var labels: [String: String] = [:]
        func collect(_ element: any XCUIElementSnapshot) {
            if element.identifier.hasPrefix(prefix) {
                labels[String(element.identifier.dropFirst(prefix.count))] = element.label
                XCTAssertNotEqual(element.elementType, .button)
            }
            for child in element.children { collect(child) }
        }
        do { collect(try app.snapshot()) }
        catch { XCTFail("Could not read the schedule preview: \(error)") }
        return labels
    }

    /// Read the assignments for the inline window from the independent, browsable month view.
    private func readCycle(in app: XCUIApplication, captureAs title: String? = nil) -> [Nights] {
        revealFullScheduleControl(app.buttons["Full cycle"], in: app)
        let inline = dayLabels(in: app)
        let dates = inline.keys.sorted().filter { inline[$0]?.hasSuffix("Before start date") == false }
        XCTAssertFalse(dates.isEmpty)
        if let title { capture(title + " schedule preview", in: app) }
        tapButton("Full cycle", in: app)
        XCTAssertTrue(app.staticTexts["schedule-cycle-month"].waitForExistence(timeout: 5))
        let sheet = app.scrollViews["schedule-options-content"]
        let caregivers = ["self", "other"].map { role in
            let label = sheet.descendants(matching: .any)["custody-key-" + role].label
            XCTAssertTrue(label.hasPrefix("Calendar key, "))
            return String(label.dropFirst("Calendar key, ".count))
        }
        var stays: [Nights] = []
        var currentMonth = dayLabels(in: app, prefix: "schedule-cycle-day-")
        for key in dates {
            if currentMonth[key] == nil {
                tapButton("Next month", in: app)
                currentMonth = dayLabels(in: app, prefix: "schedule-cycle-day-")
            }
            guard let label = currentMonth[key],
                  let owner = caregivers.first(where: { label.hasSuffix(", " + $0) }) else {
                XCTFail("Missing caregiver in the Full cycle month for \(key): \(currentMonth[key] ?? "missing date")")
                break
            }
            XCTAssertTrue(inline[key]?.contains(", " + owner) == true, "Caregiver differs on \(key)")
            if let last = stays.last, last.parent == owner {
                stays[stays.count - 1] = Nights(start: last.start, end: key, parent: owner)
            } else {
                stays.append(Nights(start: key, end: key, parent: owner))
            }
        }
        if let title { capture(title + " Full cycle month", in: app) }
        tapButton("schedule-options-close", in: app)
        return stays
    }

    private func assertVisibleCaregiverName(_ name: String, in app: XCUIApplication) throws {
        let key = app.scrollViews["schedule-options-content"].descendants(matching: .any)["custody-key-other"]
        XCTAssertEqual(key.label, "Calendar key, " + name)
        XCTAssertTrue(app.frame.contains(key.frame))
        let screen = try XCTUnwrap(app.screenshot().image.cgImage)
        let scale = CGFloat(screen.width) / app.frame.width
        let frame = key.frame.insetBy(dx: -2, dy: -2).intersection(app.frame)
        let crop = CGRect(x: (frame.minX - app.frame.minX) * scale, y: (frame.minY - app.frame.minY) * scale,
                          width: frame.width * scale, height: frame.height * scale)
        let image = try XCTUnwrap(screen.cropping(to: crop.integral))
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image).perform([request])
        let printed = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
        XCTAssertTrue(printed.contains(name), "Expected ‘\(name)’ on screen. Vision read ‘\(printed)’.")
    }

    private func saveToAppearance(_ action: String, confirmation: String? = nil, in app: XCUIApplication) {
        tapButton(action, in: app)
        XCTAssertTrue(app.staticTexts["Appearance"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.navigationBars["Custody calendar"].exists)
        if let confirmation {
            let message = app.staticTexts["custody-save-confirmation"]
            XCTAssertTrue(message.waitForExistence(timeout: 3))
            XCTAssertEqual(message.label, confirmation)
        }
    }

    private func finish(_ action: String, in app: XCUIApplication) {
        saveToAppearance(action, in: app)
        openMainCalendar(in: app)
    }

    private func openMainCalendar(in app: XCUIApplication) {
        tapButton("Open TheirWeek", in: app)
        XCTAssertTrue(app.navigationBars["Calendar"].waitForExistence(timeout: 6))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.navigationBars["Calendar"].waitForExistence(timeout: 6))
    }

    private func checkCalendar(_ cycle: [Nights], child: String, hasTime: Bool = false, in app: XCUIApplication) throws {
        let picker = app.buttons["calendar-child-picker"]
        if picker.exists {
            reveal(picker, in: app)
            picker.tap()
            tapButton(child, in: app)
        }
        let calendar = Calendar(identifier: .gregorian)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.dateFormat = "yyyy-MM-dd"
        var count = 0
        for stay in cycle {
            var day = try XCTUnwrap(formatter.date(from: stay.start))
            let end = try XCTUnwrap(formatter.date(from: stay.end))
            while day <= end {
                let key = formatter.string(from: day)
                let cell = app.buttons["calendar-day-" + key]
                if !cell.exists {
                    let firstDay = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "calendar-day-")).firstMatch.identifier
                    tapButton(firstDay < "calendar-day-" + key ? "Next month" : "Previous month", in: app)
                    XCTAssertTrue(cell.waitForExistence(timeout: 4), "\(child), \(key)")
                }
                let label = cell.label
                // A timed transition names the incoming overnight parent after the handoff time.
                XCTAssertTrue(label.hasSuffix(stay.parent), "\(child), \(key): \(label), expected \(stay.parent)")
                XCTAssertEqual(label.contains(" until "), hasTime && key == stay.start && key != cycle.first?.start, "\(child), \(key): \(label)")
                count += 1
                day = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: day))
            }
        }
        XCTAssertEqual(count, 14)
    }

    func testOneChildSeesTheirScheduleAndAllFourteenNightsInCalendar() throws {
        let app = openSchedule([names[0]])
        XCTAssertTrue(app.staticTexts["Everett’s schedule"].exists)
        XCTAssertFalse(app.buttons["Same schedule"].exists)
        let anchor = try setMondayAnchor(in: app)
        let cycle = readCycle(in: app)
        XCTAssertEqual(cycle.first?.start, anchor)
        XCTAssertEqual(cycle.first?.parent, "Patrick")
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .textClipped])
        try finishAndCheck(cycle, children: [names[0]], action: "Save schedule", in: app)
    }

    private func finishAndCheck(_ cycle: [Nights], children: [String], action: String, in app: XCUIApplication) throws {
        finish(action, in: app)
        for child in children { try checkCalendar(cycle, child: child, in: app) }
    }

    func testTwoChildrenSameScheduleSavesDisplayedNightsForBoth() throws {
        let app = openSchedule(Array(names.prefix(2)))
        XCTAssertTrue(app.buttons["Same schedule"].isSelected)
        XCTAssertTrue(app.staticTexts["Everett & Avery’s schedule"].exists)
        _ = try setMondayAnchor(in: app)
        capture("Two children sharing a schedule", in: app)
        pick(weekly, for: "pattern", in: app)
        let cycle = readCycle(in: app)
        XCTAssertEqual(cycle.map(\.parent), ["Patrick", "Co-parent"])
        try finishAndCheck(cycle, children: Array(names.prefix(2)), action: "Save for both children", in: app)
    }

    func testTwoChildrenSeparateSchedulesReviewTilesAndSaveIndependentNights() throws {
        let app = openSchedule(Array(names.prefix(2)), coParentFirstName: "Alexis")
        let anchor = try setMondayAnchor(in: app)
        tapButton("Separate schedules", in: app)
        let first = readCycle(in: app)
        tapButton("Next: Avery’s schedule", in: app)
        let everett = app.buttons["Everett"]
        XCTAssertTrue((everett.value as? String ?? "").contains("Ready"))
        XCTAssertTrue((everett.value as? String ?? "").contains(rotation))
        pick(weekly, for: "pattern", in: app)
        pick("Alexis", for: "first-parent", in: app)
        let second = readCycle(in: app)
        XCTAssertEqual(second.map(\.parent), ["Alexis", "Patrick"])
        XCTAssertEqual(second.first?.start, anchor)
        capture("Two independent custody schedules", in: app)
        chooseChild("Everett", in: app)
        XCTAssertEqual(setting("pattern", in: app), rotation)
        chooseChild("Avery", in: app)
        finish("Save both schedules", in: app)
        try checkCalendar(first, child: "Everett", in: app)
        try checkCalendar(second, child: "Avery", in: app)
    }

    private func monthEndCycle(coParent: String, in app: XCUIApplication) throws -> [Nights] {
        let calendar = Calendar(identifier: .gregorian)
        let month = try XCTUnwrap(calendar.dateInterval(of: .month, for: .now))
        var start = try XCTUnwrap(calendar.date(byAdding: .day, value: -6, to: month.end))
        _ = selectAnchor(start, in: app)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.dateFormat = "yyyy-MM-dd"
        return try [2, 2, 3, 2, 2, 3].enumerated().map { index, length in
            let end = try XCTUnwrap(calendar.date(byAdding: .day, value: length - 1, to: start))
            let stay = Nights(start: formatter.string(from: start), end: formatter.string(from: end),
                              parent: index.isMultiple(of: 2) ? "Patrick" : coParent)
            start = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: end))
            return stay
        }
    }

    func testCrossMonthPreviewStagesTheAnchorUntilDoneAndReversesBothWeeks() throws {
        let app = openSchedule(["Everett", "Elijah"])
        let date = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 28)))
        let anchor = selectAnchor(date, in: app)
        let labels = dayLabels(in: app)
        XCTAssertEqual(labels.keys.sorted().first, "2026-11-22")
        XCTAssertEqual(labels.keys.sorted().last, "2026-12-11")
        XCTAssertNil(labels["2026-12-12"])
        XCTAssertTrue(labels["2026-11-27"]?.contains("Before start date") == true)
        XCTAssertTrue(labels[anchor]?.contains("First night of the rotation") == true)
        XCTAssertFalse(labels[anchor]?.contains("Today") == true)
        XCTAssertEqual(app.staticTexts["schedule-preview-range"].label, "Nov 28 – Dec 11, 2026")
        capture("rotation-inline", in: app)

        tapButton("schedule-start-date", in: app)
        capture("rotation-start-date", in: app)
        tapButton("Next month", in: app)
        XCTAssertFalse(app.buttons["schedule-start-day-2026-12-02"].isSelected)
        tapButton("Previous month", in: app)
        XCTAssertTrue(app.buttons["schedule-start-day-" + anchor].isSelected)
        tapButton("schedule-start-day-2026-11-24", in: app)
        XCTAssertTrue(app.buttons["schedule-start-day-2026-11-24"].isSelected)
        XCTAssertTrue(app.buttons["schedule-start-day-2026-11-25"].label.contains("Patrick"))
        tapButton("schedule-options-close", in: app)
        XCTAssertEqual(dayLabels(in: app), labels)

        tapButton("schedule-start-date", in: app)
        tapButton("Next month", in: app)
        tapButton("schedule-start-day-2026-12-02", in: app)
        for (day, owner) in [("02", "Patrick"), ("03", "Patrick"), ("04", "Co-parent"),
                             ("05", "Co-parent"), ("06", "Patrick"), ("07", "Patrick"), ("08", "Patrick")] {
            XCTAssertTrue(app.buttons["schedule-start-day-2026-12-" + day].label.contains(owner))
        }
        tapButton("Done", in: app)
        XCTAssertTrue(dayLabels(in: app)["2026-12-02"]?.contains("First night of the rotation") == true)
        _ = selectAnchor(date, in: app)
        pick("Co-parent", for: "first-parent", in: app)
        let reversed = dayLabels(in: app)
        for (day, label) in labels where day >= anchor {
            let expected = label.contains("Co-parent") ? "Patrick" : "Co-parent"
            XCTAssertTrue(reversed[day]?.contains(expected) == true, "Expected \(expected) on \(day)")
        }
        capture("rotation-reversed", in: app)
        let expected = readCycle(in: app)
        try finishAndCheck(expected, children: ["Everett", "Elijah"], action: "Save for both children", in: app)
        XCTAssertTrue(calendarCell("2026-12-12", in: app).label.hasSuffix("Co-parent"))
    }

    func testFullCycleBrowsesTheDraftAndRestoresTheEditor() throws {
        let app = openSchedule(["Everett", "Elijah"])
        let start = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 28)))
        _ = selectAnchor(start, in: app)
        let anchor = setting("start-date", in: app)
        let fullCycle = app.buttons["Full cycle"]
        let month = app.staticTexts["schedule-cycle-month"]
        let dayPrefix = "schedule-cycle-day-"
        var december: [String: String] = [:]
        var patrickColor: [Data] = []
        var coParentColor: [Data] = []
        for reversing in [false, true] {
            if reversing { pick("Co-parent", for: "first-parent", in: app) }
            revealFullScheduleControl(fullCycle, in: app)
            let editorY = fullCycle.frame.minY
            tapButton("Full cycle", in: app)
            XCTAssertEqual(month.label, "November 2026")
            XCTAssertTrue(app.staticTexts["Everett & Elijah’s schedule"].exists)
            let november = dayLabels(in: app, prefix: dayPrefix)
            XCTAssertEqual(november.count, 30)
            XCTAssertTrue(november["2026-11-27"]?.hasSuffix("Unscheduled") == true)
            let first = reversing ? "Co-parent" : "Patrick"
            let second = reversing ? "Patrick" : "Co-parent"
            XCTAssertTrue(november["2026-11-28"]?.hasSuffix(first) == true)
            XCTAssertTrue(november["2026-11-29"]?.hasSuffix(first) == true)
            XCTAssertTrue(november["2026-11-30"]?.hasSuffix(second) == true)
            tapButton("Next month", in: app)
            XCTAssertEqual(month.label, "December 2026")
            let dates = dayLabels(in: app, prefix: dayPrefix)
            XCTAssertEqual(dates.count, 31)
            for (day, owner) in [("01", second), ("02", first), ("03", first), ("04", first), ("05", second),
                                 ("06", second), ("07", first), ("08", first), ("09", second), ("10", second),
                                 ("11", second), ("12", first)] {
                XCTAssertTrue(dates["2026-12-" + day]?.hasSuffix(", " + owner) == true, "\(day), \(owner)")
            }
            let dayOne = app.descendants(matching: .any)[dayPrefix + "2026-12-01"]
            let dayTwo = app.descendants(matching: .any)[dayPrefix + "2026-12-02"]
            let one = try bandColors(in: dayOne, app: app)
            let two = try bandColors(in: dayTwo, app: app)
            if reversing {
                XCTAssertEqual(one, patrickColor)
                XCTAssertEqual(two, coParentColor)
                for (key, label) in december {
                    let owner = label.hasSuffix("Patrick") ? "Co-parent" : "Patrick"
                    XCTAssertTrue(dates[key]?.hasSuffix(owner) == true)
                }
            } else {
                december = dates
                patrickColor = two
                coParentColor = one
                XCTAssertNotEqual(patrickColor, coParentColor)
                dayTwo.tap()
                XCTAssertEqual(dayLabels(in: app, prefix: dayPrefix), dates)
                XCTAssertFalse(app.buttons["calendar-day-close"].exists)
                tapButton("Next month", in: app)
                XCTAssertEqual(month.label, "January 2027")
                XCTAssertEqual(dayLabels(in: app, prefix: dayPrefix).count, 31)
                let january31 = app.descendants(matching: .any)[dayPrefix + "2027-01-31"]
                XCTAssertTrue(january31.label.hasSuffix("Co-parent"))
                tapButton("Previous month", in: app)
                XCTAssertEqual(dayLabels(in: app, prefix: dayPrefix), dates)
                capture("Full cycle December, Patrick first", in: app)
            }
            tapButton("schedule-options-close", in: app)
            XCTAssertTrue(fullCycle.waitForExistence(timeout: 5))
            XCTAssertEqual(fullCycle.frame.minY, editorY, accuracy: 1)
            XCTAssertEqual(setting("start-date", in: app), anchor)
            XCTAssertTrue(app.buttons["Same schedule"].isSelected)
        }
    }

    func testMonthEndRotationMatchesBothModesAndEachSavedCalendar() throws {
        let siblings = Array(names.prefix(2))
        let app = openSchedule(siblings, coParentFirstName: "Alexis")
        let expected = try monthEndCycle(coParent: "Alexis", in: app)
        XCTAssertEqual(setting("first-parent", in: app), "Patrick")
        XCTAssertEqual(setting("handoff", in: app), "Add time · " + localZoneName)
        XCTAssertEqual(readCycle(in: app, captureAs: "Shared schedule"), expected)
        tapButton("Separate schedules", in: app)
        XCTAssertEqual(readCycle(in: app, captureAs: "Separate schedule"), expected)
        tapButton("Next: Avery’s schedule", in: app)
        saveToAppearance("Save both schedules", confirmation: "Schedules saved for Everett and Avery", in: app)
        tapButton("Back", in: app)
        XCTAssertTrue(app.buttons["Separate schedules"].isSelected, "The chosen mode survives identical child schedules.")
        XCTAssertEqual(readCycle(in: app), expected)
        finish("Save both schedules", in: app)
        for child in siblings {
            try checkCalendar(expected, child: child, in: app)
        }
    }

    func testLongCoParentGivenNameIsReadableInBothPreviewsAtLargeText() throws {
        let given = "Alexandria Rose"
        let app = openSchedule(Array(names.prefix(2)), coParentFirstName: given)
        let expected = try monthEndCycle(coParent: given, in: app)
        tapButton("Skip for now", in: app)
        tapButton("Dark", in: app)
        tapButton("Back", in: app)
        app.terminate()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityMedium.rawValue]
        app.launch()
        XCTAssertTrue(app.staticTexts["Custody schedule"].waitForExistence(timeout: 8))
        tapButton("Separate schedules", in: app)
        XCTAssertEqual(readCycle(in: app, captureAs: "Large text dark"), expected)
        tapButton("Full cycle", in: app)
        try assertVisibleCaregiverName(given, in: app)
        try app.performAccessibilityAudit(for: .sufficientElementDescription)
        tapButton("Close", in: app)
        app.scrollViews.firstMatch.swipeDown(velocity: .fast)
        try app.performAccessibilityAudit(for: .sufficientElementDescription)
    }

    func testFiveChildrenSharedSaveAppliesToEveryListedChild() throws {
        let app = openSchedule(names)
        XCTAssertTrue(app.staticTexts["Schedule for all 5 children"].exists)
        for child in names {
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", child)).firstMatch.exists, child)
        }
        pick(weekly, for: "pattern", in: app)
        pick("Co-parent", for: "first-parent", in: app)
        let shared = readCycle(in: app)
        XCTAssertEqual(shared.map(\.parent), ["Co-parent", "Patrick"])
        try finishAndCheck(shared, children: names, action: "Save for all 5 children", in: app)
    }

    func testFiveChildrenCopyAndReviewRestoreAndSaveEachCalendar() throws {
        let app = openSchedule(names)
        tapButton("Separate schedules", in: app)
        let everett = readCycle(in: app)
        tapButton("Next: Avery’s schedule", in: app)
        pick(weekly, for: "pattern", in: app)
        pick("Co-parent", for: "first-parent", in: app)
        let avery = readCycle(in: app)
        tapButton("Next: Riley’s schedule", in: app)
        let progress = app.buttons["schedule-child-picker"]
        XCTAssertTrue((progress.value as? String ?? "").contains("2 of 5 ready"))
        capture("Five children with Riley editing", in: app)
        tapButton("schedule-child-picker", in: app)
        XCTAssertTrue(app.staticTexts["Choose a child"].exists)
        let rows = names.map { app.buttons[$0] }
        for (index, status) in ["Ready", "Ready", "Editing", "To set up", "To set up"].enumerated() {
            XCTAssertTrue((rows[index].value as? String ?? "").contains(status), rows[index].debugDescription)
            if index > 0 { XCTAssertGreaterThan(rows[index].frame.minY, rows[index - 1].frame.minY) }
        }
        capture("Choose a child for custody setup", in: app)
        tapButton("Quinn", in: app)
        XCTAssertTrue((progress.value as? String ?? "").contains("2 of 5 ready"))
        chooseChild("Riley", in: app)
        tapButton("Copy from a sibling", in: app)
        tapButton("Everett", in: app)
        XCTAssertEqual(readCycle(in: app), everett)
        setNineAM(for: "recurring", in: app)
        let rileyTime = setting("handoff", in: app)
        XCTAssertFalse(rileyTime.contains("Add time"))
        tapButton("Same schedule", in: app)
        XCTAssertTrue(setting("handoff", in: app).contains("Add time"))
        XCTAssertTrue(app.buttons["Save for all 5 children"].exists)
        tapButton("Separate schedules", in: app)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.staticTexts["Custody schedule"].waitForExistence(timeout: 7))
        XCTAssertTrue(app.buttons["Separate schedules"].isSelected)
        XCTAssertTrue(progress.label.contains("Riley"))
        XCTAssertEqual(setting("handoff", in: app), rileyTime)
        chooseChild("Everett", in: app)
        XCTAssertTrue(setting("handoff", in: app).contains("Add time"))
        chooseChild("Avery", in: app)
        XCTAssertEqual(setting("pattern", in: app), weekly)
        pick("Patrick", for: "first-parent", in: app)
        XCTAssertTrue((progress.value as? String ?? "").contains("1 of 5 ready"))
        pick("Co-parent", for: "first-parent", in: app)
        tapButton("Next: Riley’s schedule", in: app)
        let riley = readCycle(in: app)
        tapButton("Next: Quinn’s schedule", in: app)
        let quinn = readCycle(in: app)
        tapButton("Next: Jordan’s schedule", in: app)
        let jordan = readCycle(in: app)
        XCTAssertTrue((progress.value as? String ?? "").contains("4 of 5 ready"))
        saveToAppearance("Save all 5 schedules", confirmation: "5 schedules saved", in: app)
        openMainCalendar(in: app)
        for (child, cycle) in zip(names, [everett, avery, riley, quinn, jordan]) {
            try checkCalendar(cycle, child: child, hasTime: child == "Riley", in: app)
        }
    }

    func testBackAndSkipLeaveReviewedChildrenUnscheduled() throws {
        let app = openSchedule(Array(names.prefix(2)))
        tapButton("Separate schedules", in: app)
        tapButton("Next: Avery’s schedule", in: app)
        tapButton("Back", in: app)
        XCTAssertTrue(app.staticTexts["Add a co-parent"].waitForExistence(timeout: 5))
        tapButton("Skip for now", in: app)
        XCTAssertTrue(app.buttons["Save both schedules"].waitForExistence(timeout: 5))
        tapButton("Skip for now", in: app)
        XCTAssertTrue(app.staticTexts["Appearance"].waitForExistence(timeout: 6))
        tapButton("Dark", in: app)
        tapButton("Back", in: app)
        XCTAssertTrue(app.buttons["Save both schedules"].waitForExistence(timeout: 5))
        let image = try XCTUnwrap(app.screenshot().image.cgImage)
        let edge = try XCTUnwrap(image.cropping(to: CGRect(x: 2, y: image.height / 2, width: 1, height: 1)))
        var pixel = [UInt8](repeating: 0, count: 4)
        try pixel.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                                  bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(edge, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        XCTAssertLessThan(pixel[0], 55, "Saved Dark appearance should use a dark page background")
        capture("Custody schedules in the saved dark appearance", in: app)
        tapButton("Skip for now", in: app)
        tapButton("Open TheirWeek", in: app)
        for child in names.prefix(2) {
            tapButton("calendar-child-picker", in: app)
            tapButton(child, in: app)
            let cells = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "calendar-day-"))
            XCTAssertGreaterThanOrEqual(cells.count, 28)
            XCTAssertTrue(cells.allElementsBoundByIndex.allSatisfy { $0.label.contains("Unscheduled") })
        }
    }

    func testNoChildrenCanSkipCustodySetup() {
        let app = openSchedule([])
        XCTAssertFalse(app.buttons["Same schedule"].exists)
        XCTAssertFalse(app.buttons["Save schedule"].exists)
        tapButton("Skip for now", in: app)
        XCTAssertTrue(app.staticTexts["Appearance"].waitForExistence(timeout: 6))
    }

    private func revealFullScheduleControl(_ control: XCUIElement, in app: XCUIApplication) {
        reveal(control, in: app)
        let leadingAction = app.buttons["Back"].exists ? app.buttons["Back"] : app.buttons["Close"]
        let toolbarBottom = leadingAction.exists ? leadingAction.frame.maxY : app.frame.minY
        let footer = app.buttons["schedule-primary"]
        let bottom = footer.exists && control.identifier != "schedule-primary"
            ? app.frame.maxY - footer.frame.minY + 8 : 8
        let safe = app.frame.inset(by: UIEdgeInsets(top: max(24, toolbarBottom + 3), left: 0, bottom: bottom, right: 0))
        let origin = app.coordinate(withNormalizedOffset: .zero)
        for _ in 0..<12 where !safe.contains(control.frame) {
            let distanceToCenter = control.frame.midY - safe.midY
            let distance = max(-safe.height * 0.55, min(safe.height * 0.55, distanceToCenter))
            let y = safe.minY + safe.height * (distance > 0 ? 0.82 : 0.18)
            let start = origin.withOffset(CGVector(dx: safe.midX, dy: y))
            start.press(forDuration: 0.12, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -distance)),
                        withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        XCTAssertTrue(safe.contains(control.frame), control.debugDescription)
    }

    func testNarrowPhoneAtLargestTextKeepsLongNamesAndReviewActionReachable() throws {
        let children = ["Alexandria Rose-Marie", "Christopher Alexander", "Jacqueline Isabelle"]
        let app = openSchedule(children)
        app.terminate()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue]
        app.launch()
        tapButton("Separate schedules", in: app)
        let selector = app.buttons["schedule-child-picker"]
        revealFullScheduleControl(selector, in: app)
        XCTAssertTrue(selector.label.contains(children[0]))
        XCTAssertTrue((selector.value as? String ?? "").contains("0 of 3 ready"))
        capture("Long child name and progress on a narrow iPhone", in: app)
        tapButton("schedule-child-picker", in: app)
        for child in children { XCTAssertTrue(app.buttons[child].exists) }
        try app.performAccessibilityAudit(for: [.sufficientElementDescription])
        tapButton(children[0], in: app)
        let action = app.buttons["Next: \(children[1])’s schedule"]
        revealFullScheduleControl(action, in: app)
        XCTAssertGreaterThanOrEqual(action.frame.height, 44)
        action.tap()
        XCTAssertTrue(selector.label.contains(children[1]))
        XCTAssertTrue((selector.value as? String ?? "").contains("1 of 3 ready"))
        tapButton("schedule-pattern", in: app)
        XCTAssertTrue(app.staticTexts["Choose a pattern"].waitForExistence(timeout: 5))
        tapButton("schedule-options-close", in: app)
        XCTAssertEqual(setting("pattern", in: app), rotation)
        XCTAssertTrue(app.buttons["schedule-primary"].isHittable)
    }
}

extension CustodySetupFlowTests {
    func testFixedWeekdaysAndCustomBlocksUseSelectedStartAndFirstNight() throws {
        let app = openSchedule(["Ellis"])
        let monday = try setMondayAnchor(in: app)
        pick("2–2–5–5", for: "pattern", in: app)
        tapButton("schedule-first-parent", in: app)
        tapButton("schedule-alternate-other", in: app)
        tapButton("Done", in: app)
        let fixed = readCycle(in: app)
        XCTAssertEqual(fixed.first?.start, monday)
        XCTAssertEqual(fixed.first?.parent, "Patrick")
        XCTAssertEqual(fixed[1].parent, "Co-parent")

        tapButton("schedule-pattern", in: app)
        tapButton("Custom", in: app)
        XCTAssertTrue(app.staticTexts["Repeating blocks"].waitForExistence(timeout: 5))
        tapButton("Add block", in: app)
        tapButton("Done", in: app)
        pick("Co-parent", for: "first-parent", in: app)
        let custom = readCycle(in: app)
        XCTAssertEqual(custom.first?.start, monday)
        XCTAssertEqual(custom.map(\.parent), ["Co-parent", "Patrick", "Co-parent"])
        finish("Save schedule", in: app)
        XCTAssertTrue(app.buttons["calendar-day-" + monday].label.contains("Co-parent"))
    }
}

extension CustodySetupFlowTests {
    func testDeferredSharedSetupResumesFromCalendarInSavedDarkAppearance() throws {
        let app = openSchedule(["Everett", "Avery"])
        tapButton("Skip for now", in: app)
        tapButton("Dark", in: app)
        tapButton("Open TheirWeek", in: app)
        XCTAssertTrue(app.navigationBars["Calendar"].waitForExistence(timeout: 6))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.navigationBars["Calendar"].waitForExistence(timeout: 6))
        tapButton("Calendar options", in: app)
        tapButton("Finish schedule setup", in: app)
        XCTAssertTrue(app.staticTexts["Everett & Avery’s schedule"].waitForExistence(timeout: 6))
        tapButton("Separate schedules", in: app)
        tapButton("Next: Avery’s schedule", in: app)
        pick(weekly, for: "pattern", in: app)
        XCTAssertTrue(app.buttons["Save both schedules"].isEnabled)
        capture("Two separate schedules in dark mode", in: app)
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .textClipped])
        tapButton("Close", in: app)
        XCTAssertTrue(app.navigationBars["Calendar"].waitForExistence(timeout: 5))
        let day = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "calendar-day-")).firstMatch
        XCTAssertTrue(day.label.contains("Unscheduled"))
    }
}

extension CustodySetupFlowTests {
    private func setNineAM(for timing: String, in app: XCUIApplication) {
        tapButton(timing == "pickup" ? "schedule-initial-pickup" : "schedule-handoff", in: app)
        if timing == "recurring" {
            let toggle = app.switches["schedule-recurring-enabled"].firstMatch
            XCTAssertTrue(toggle.waitForExistence(timeout: 5))
            toggle.tap()
        }
        let picker = app.datePickers["schedule-" + timing + "-time"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.tap()
        let wheels = app.pickerWheels
        XCTAssertTrue(wheels.firstMatch.waitForExistence(timeout: 5), app.datePickers.debugDescription)
        let hour = wheels.element(boundBy: 0)
        if hour.value as? String != "9" { hour.adjust(toPickerWheelValue: "9") }
        let minute = wheels.element(boundBy: 1)
        if minute.value as? String != "00" { minute.adjust(toPickerWheelValue: "00") }
        if wheels.count == 3, wheels.element(boundBy: 2).value as? String != "AM" {
            wheels.element(boundBy: 2).adjust(toPickerWheelValue: "AM")
        }
        tapButton("Done", in: app)
    }

    private func selectCalendarChild(_ name: String, in app: XCUIApplication) {
        tapButton("calendar-child-picker", in: app)
        tapButton(name, in: app)
    }

    private func calendarCell(_ key: String, in app: XCUIApplication) -> XCUIElement {
        let cell = app.buttons["calendar-day-" + key]
        while !cell.exists {
            let first = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-'")).firstMatch
            guard first.exists else { break }
            let previous = first.identifier
            tapButton(previous < "calendar-day-" + key ? "Next month" : "Previous month", in: app)
            guard first.identifier != previous else { break }
        }
        XCTAssertTrue(cell.waitForExistence(timeout: 4), "Missing calendar day " + key)
        return cell
    }

    private func dayDetail(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func verifyNight(_ key: String, through end: String, parent: String, in app: XCUIApplication) throws {
        calendarCell(key, in: app).tap()
        let stay = app.dayStayHeadings.matching(NSPredicate(format: "label BEGINSWITH %@", "With " + parent + ",")).firstMatch
        XCTAssertTrue(stay.waitForExistence(timeout: 4))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let first = try XCTUnwrap(formatter.date(from: key))
        let last = try XCTUnwrap(formatter.date(from: end))
        let summary = app.staticTexts["calendar-stay-dates"].label
        let calendar = try XCTUnwrap(formatter.calendar)
        let nights = try XCTUnwrap(calendar.dateComponents([.day], from: first, to: last).day) + 1
        XCTAssertTrue(summary.hasPrefix("\(nights) \(nights == 1 ? "night" : "nights") with \(parent),"), summary)
        for date in Set([first, last]) {
            XCTAssertTrue(summary.contains(date.formatted(.dateTime.weekday(.wide).month(.wide).day())), summary)
            XCTAssertTrue(summary.contains(date.formatted(.dateTime.year())), summary)
        }
    }

    /// Sample the band away from the numeral and selected-day outline.
    private func bandColors(on key: String, in app: XCUIApplication) throws -> [Data] {
        try bandColors(in: calendarCell(key, in: app), app: app)
    }

    private func bandColors(in cell: XCUIElement, app: XCUIApplication) throws -> [Data] {
        reveal(cell, in: app)
        let frame = cell.frame
        let image = try XCTUnwrap(app.screenshot().image.cgImage)
        let scale = CGFloat(image.width) / app.frame.width
        return try [0.18, 0.82].map { fraction in
            let x = (frame.minX + frame.width * fraction - app.frame.minX) * scale
            // Calendar reserves a footer under the band for pickups and event dots.
            let y = (frame.maxY - 17 - app.frame.minY) * scale
            let sample = try XCTUnwrap(image.cropping(to: CGRect(x: x.rounded(), y: y.rounded(), width: 1, height: 1)))
            let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                                  space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return Data(bytes: try XCTUnwrap(context.data), count: 3)
        }
    }

    func testLocalNamesAndPatternSheetsPreserveTheDraft() {
        let app = openSchedule(["Everett", "Elijah"], nameParent: false)
        let firstName = app.textFields["schedule-parent-first-name"]
        let saveName = app.buttons["schedule-parent-name-save"]
        XCTAssertFalse(saveName.isEnabled)
        firstName.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        for letter in "Patrick" {
            app.keyboards.keys.matching(NSPredicate(format: "label ==[c] %@", String(letter))).firstMatch.tap()
        }
        capture("Add parent name", in: app)
        saveName.tap()
        XCTAssertTrue(firstName.waitForNonExistence(timeout: 5))
        let original = readCycle(in: app)
        XCTAssertEqual(original.prefix(3).map(\.parent), ["Patrick", "Co-parent", "Patrick"])
        tapButton("schedule-first-parent", in: app)
        XCTAssertTrue(app.staticTexts["Who has the first night?"].exists)
        tapButton("schedule-add-coparent-name", in: app)
        firstName.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        firstName.typeText("Alexis\n")
        XCTAssertTrue(firstName.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["schedule-first-other"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["schedule-first-other"].label, "Alexis")
        capture("Named first parent choices", in: app)
        tapButton("schedule-options-close", in: app)
        let named = readCycle(in: app)
        XCTAssertEqual(named.map(\.start), original.map(\.start))
        XCTAssertEqual(named.prefix(3).map(\.parent), ["Patrick", "Alexis", "Patrick"])
        tapButton("schedule-pattern", in: app)
        XCTAssertTrue(app.staticTexts["Choose a pattern"].exists)
        let options = [
            (rotation, "Two nights each, then three with the first parent. The order reverses the next week."),
            (weekly, "Seven nights with each parent, alternating."),
            ("2–2–5–5", "Two nights each, then five nights each."),
            ("Custom", "Set a repeating schedule for each parent.")
        ]
        for (name, description) in options {
            XCTAssertEqual(app.buttons[name].value as? String, description)
        }
        capture("Pattern sheet", in: app)
        tapButton("schedule-options-close", in: app)
        XCTAssertEqual(readCycle(in: app), named)
        XCTAssertTrue(app.buttons["schedule-initial-pickup"].label.contains("Add first-day pickup"))
        XCTAssertEqual(setting("handoff", in: app), "Add time · " + localZoneName)
        app.terminate()
        app.launch()
        XCTAssertEqual(readCycle(in: app), named)
        XCTAssertFalse(app.textFields["schedule-parent-first-name"].exists)
    }

    func testSharedFirstNightSavedForBothAndCorrectedFromCalendar() throws {
        let app = openSchedule(["Everett", "Elijah"], coParentFirstName: "Alexis")
        let anchor = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 26)))
        let start = selectAnchor(anchor, in: app)
        let cycle = [
            Nights(start: start, end: "2026-11-27", parent: "Patrick"),
            Nights(start: "2026-11-28", end: "2026-11-29", parent: "Alexis"),
            Nights(start: "2026-11-30", end: "2026-12-02", parent: "Patrick"),
            Nights(start: "2026-12-03", end: "2026-12-04", parent: "Alexis"),
            Nights(start: "2026-12-05", end: "2026-12-06", parent: "Patrick"),
            Nights(start: "2026-12-07", end: "2026-12-09", parent: "Alexis")
        ]
        XCTAssertEqual(readCycle(in: app), cycle)
        XCTAssertEqual(setting("handoff", in: app), "Add time · " + localZoneName)
        XCTAssertEqual(setting("start-date", in: app), anchor.formatted(.dateTime.month(.abbreviated).day().year()))
        capture("Shared November schedule in onboarding", in: app)
        pick("Alexis", for: "first-parent", in: app)
        XCTAssertEqual(Array(readCycle(in: app).prefix(3)).map(\.parent), ["Alexis", "Patrick", "Alexis"])
        pick("Patrick", for: "first-parent", in: app)
        saveToAppearance("Save for both children", confirmation: "Schedule saved for Everett and Elijah", in: app)
        capture("Shared schedule saved directly to Appearance", in: app)
        tapButton("Back", in: app)
        XCTAssertTrue(app.buttons["Same schedule"].isSelected)
        XCTAssertEqual(readCycle(in: app), cycle)
        XCTAssertEqual(setting("handoff", in: app), "Add time · " + localZoneName)
        finish("Save for both children", in: app)
        for child in ["Everett", "Elijah"] {
            selectCalendarChild(child, in: app)
            let colors = try bandColors(on: start, in: app)
            XCTAssertEqual(colors[0], colors[1])
            XCTAssertTrue(calendarCell(start, in: app).label.hasSuffix("Patrick"))
            try verifyNight(start, through: cycle[0].end, parent: "Patrick", in: app)
            XCTAssertTrue(app.weekHandoffLabelsRestoringDay(on: start).isEmpty)
            if child == "Everett" { capture("First night without a pickup", in: app) }
            tapButton("Close", in: app)
        }

        tapButton("calendar-child-picker", in: app)
        tapButton("All children", in: app)
        tapButton("Calendar options", in: app)
        tapButton("Edit schedule", in: app)
        XCTAssertTrue(app.staticTexts["Everett & Elijah’s schedule"].exists)
        XCTAssertFalse(app.buttons["Same schedule"].exists)
        XCTAssertEqual(readCycle(in: app), cycle)
        capture("Shared November schedule from Calendar", in: app)
        pick("Alexis", for: "first-parent", in: app)
        let reversed = readCycle(in: app)
        XCTAssertEqual(Array(reversed.prefix(3)).map(\.parent), ["Alexis", "Patrick", "Alexis"])
        tapButton("Save schedule", in: app)
        XCTAssertTrue(app.navigationBars["Calendar"].waitForExistence(timeout: 5))
        app.terminate()
        app.launch()
        for child in ["Everett", "Elijah"] {
            selectCalendarChild(child, in: app)
            try verifyNight(start, through: cycle[0].end, parent: "Alexis", in: app)
            tapButton("Close", in: app)
        }

        tapButton("Calendar options", in: app)
        tapButton("Edit schedule", in: app)
        XCTAssertTrue(app.staticTexts["Elijah’s schedule"].exists)
        XCTAssertEqual(readCycle(in: app), reversed)
        pick(weekly, for: "pattern", in: app)
        tapButton("Save schedule", in: app)
        selectCalendarChild("Everett", in: app)
        tapButton("Calendar options", in: app)
        tapButton("Edit schedule", in: app)
        XCTAssertEqual(setting("pattern", in: app), rotation)
        XCTAssertEqual(readCycle(in: app), reversed)
    }

    func testRecurringNineAMHandoffStartsOnLaterTransferAndRestoresSeparateSchedules() throws {
        let app = openSchedule(["Everett", "Elijah"], coParentFirstName: "Alexis")
        tapButton("Separate schedules", in: app)
        setNineAM(for: "recurring", in: app)
        let everett = readCycle(in: app)
        tapButton("Next: Elijah’s schedule", in: app)
        pick(weekly, for: "pattern", in: app)
        pick("Alexis", for: "first-parent", in: app)
        let elijah = readCycle(in: app)
        saveToAppearance("Save both schedules", confirmation: "Schedules saved for Everett and Elijah", in: app)
        tapButton("Back", in: app)
        XCTAssertTrue(app.buttons["Separate schedules"].isSelected)
        chooseChild("Elijah", in: app)
        XCTAssertEqual(readCycle(in: app), elijah)
        XCTAssertEqual(setting("handoff", in: app), "Add time · " + localZoneName)
        chooseChild("Everett", in: app)
        XCTAssertEqual(readCycle(in: app), everett)
        XCTAssertTrue(setting("handoff", in: app).contains("9:00"))
        XCTAssertTrue(setting("handoff", in: app).contains(localZoneName))
        finish("Save both schedules", in: app)
        selectCalendarChild("Everett", in: app)
        let first = everett[0].start
        let transfer = everett[1].start
        let later = everett[1].end
        let ownColor = try bandColors(on: first, in: app)
        XCTAssertEqual(ownColor[0], ownColor[1])
        let transferColors = try bandColors(on: transfer, in: app)
        let otherColor = try bandColors(on: later, in: app)
        XCTAssertEqual(otherColor[0], otherColor[1])
        XCTAssertNotEqual(ownColor[0], otherColor[0])
        XCTAssertEqual(transferColors, otherColor, "After a 9 AM handoff, Alexis has the majority of the day.")
        let legend = dayDetail("custody-key-other", in: app)
        XCTAssertTrue(legend.label.hasSuffix("Alexis"))
        XCTAssertFalse(calendarCell(first, in: app).label.contains("9:00"))
        try verifyNight(first, through: everett[0].end, parent: "Patrick", in: app)
        XCTAssertTrue(app.weekHandoffLabelsRestoringDay(on: first).isEmpty)
        tapButton("Close", in: app)
        let transferLabel = calendarCell(transfer, in: app).label
        XCTAssertTrue(transferLabel.contains("Patrick until 9:00"), transferLabel)
        XCTAssertTrue(transferLabel.hasSuffix("then Alexis"), transferLabel)
        capture("First night and nine AM transfer to Alexis", in: app)
        try verifyNight(transfer, through: everett[1].end, parent: "Alexis", in: app)
        let transfers = app.weekHandoffLabelsRestoringDay(on: transfer)
        XCTAssertTrue(transfers.contains { $0.contains("Alexis picks up") && $0.contains("Everett") && $0.contains("9:00") },
                      transfers.joined(separator: ", "))
        capture("Recorded nine AM recurring transfer", in: app)
        tapButton("Close", in: app)
        selectCalendarChild("Elijah", in: app)
        tapButton("Calendar options", in: app)
        tapButton("Edit schedule", in: app)
        XCTAssertTrue(app.staticTexts["Elijah’s schedule"].exists)
        XCTAssertEqual(readCycle(in: app), elijah)
        tapButton("Close", in: app)
        selectCalendarChild("Everett", in: app)
        tapButton("Calendar options", in: app)
        tapButton("Edit schedule", in: app)
        XCTAssertEqual(readCycle(in: app), everett)
        XCTAssertTrue(setting("handoff", in: app).contains("9:00"))
    }

    func testExplicitNineAMFirstDayPickupKeepsOvernightColorAndUnknownEarlierCaregiver() throws {
        let app = openSchedule(["Everett"], coParentFirstName: "Alexis")
        setNineAM(for: "pickup", in: app)
        let stays = readCycle(in: app)
        finish("Save schedule", in: app)
        let start = stays[0].start
        let initial = try bandColors(on: start, in: app)
        let second = try bandColors(on: stays[0].end, in: app)
        XCTAssertEqual(initial, second)
        XCTAssertEqual(initial[0], initial[1])
        let grid = calendarCell(start, in: app).label
        XCTAssertTrue(grid.contains("Pickup at 9:00"), grid)
        XCTAssertFalse(grid.contains("Unscheduled"), grid)
        XCTAssertFalse(grid.contains("Alexis"), grid)
        try verifyNight(start, through: stays[0].end, parent: "Patrick", in: app)
        let transfers = app.weekHandoffLabelsRestoringDay(on: start)
        XCTAssertTrue(transfers.contains { $0.contains("Patrick picks up") && $0.contains("Everett") && $0.contains("9:00") },
                      transfers.joined(separator: ", "))
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Unscheduled'")).firstMatch.exists)
        capture("Explicit first-day pickup with overnight parent", in: app)
        tapButton("Close", in: app)
        let later = calendarCell(stays[1].start, in: app)
        XCTAssertFalse(later.label.contains("9:00"))
        XCTAssertFalse(later.label.contains("Pickup"))
        XCTAssertTrue(later.label.hasSuffix("Alexis"))

        tapButton("Calendar options", in: app)
        tapButton("Edit schedule", in: app)
        pick(weekly, for: "pattern", in: app)
        tapButton("Save schedule", in: app)
        tapButton("Calendar options", in: app)
        tapButton("Edit schedule", in: app)
        let savedPickup = app.buttons["schedule-initial-pickup"]
        XCTAssertTrue((savedPickup.label + (savedPickup.value as? String ?? "")).contains("9:00"))
        tapButton("schedule-initial-pickup", in: app)
        tapButton("schedule-remove-pickup", in: app)
        XCTAssertTrue(savedPickup.label.contains("Add first-day pickup"))
        tapButton("Save schedule", in: app)
        XCTAssertFalse(calendarCell(start, in: app).label.contains("Pickup"))
    }

    func testConnectedSharedCalendarEditKeepsAgreedNightsUntilEachSiblingIsApproved() {
        let app = XCUIApplication()
        app.launchEnvironment = ["TW_TEST_RUN": UUID().uuidString, "TW_TEST_JOINED_FAMILY": "1",
                                 "TW_TEST_SKIP_SETUP": "1", "TW_TEST_CALENDAR_NOVEMBER": "1",
                                 "TW_TEST_SIBLING_STAY": "pending-swaps"]
        app.launchCalendar()
        let anchor = calendarCell("2026-11-25", in: app)
        XCTAssertTrue(anchor.label.contains("Patrick"), anchor.label)
        tapButton("Calendar options", in: app)
        tapButton("Edit schedule", in: app)
        pick("Alexis", for: "first-parent", in: app)
        tapButton("Send for approval", in: app)
        XCTAssertTrue(anchor.waitForExistence(timeout: 6))
        XCTAssertTrue(anchor.label.contains("Patrick"), anchor.label)

        app.terminate()
        app.launchEnvironment["TW_TEST_SWAP_RECIPIENT"] = "1"
        app.launch()
        let children = ["Everett", "Elijah", "Jordon", "Julio"]
        for (index, child) in children.enumerated() {
            app.openHomeRequestList()
            let pending = app.buttons.matching(NSPredicate(
                format: "identifier BEGINSWITH 'schedule-request-' AND label CONTAINS 'From Patrick' AND label CONTAINS 'Review'"
            ))
            XCTAssertEqual(pending.count, children.count - index)
            let row = pending.matching(NSPredicate(format: "label CONTAINS %@", child)).firstMatch
            XCTAssertTrue(row.exists)
            reveal(row, in: app)
            row.tap()
            tapButton("schedule-request-approve", in: app)
            tapButton("accepted-cycle-calendar", in: app)
            XCTAssertTrue(anchor.label.contains("Alexis"), anchor.label)
        }
    }

    func testConnectedCalendarEditAppliesToOneChildAfterCounterproposalApproval() {
        let app = XCUIApplication()
        app.launchEnvironment = ["TW_TEST_RUN": UUID().uuidString, "TW_TEST_JOINED_FAMILY": "1",
                                 "TW_TEST_SKIP_SETUP": "1", "TW_TEST_CALENDAR_NOVEMBER": "1",
                                 "TW_TEST_SIBLING_STAY": "pending-swaps"]
        app.launchCalendar()
        selectCalendarChild("Everett", in: app)
        let anchor = calendarCell("2026-11-25", in: app)
        XCTAssertTrue(anchor.label.contains("Patrick"), anchor.label)
        tapButton("Calendar options", in: app)
        tapButton("Edit schedule", in: app)
        XCTAssertEqual(setting("pattern", in: app), rotation)
        XCTAssertEqual(setting("first-parent", in: app), "Patrick")
        XCTAssertTrue(setting("handoff", in: app).contains("9:00"))
        pick("Alexis", for: "first-parent", in: app)
        tapButton("Send for approval", in: app)
        XCTAssertTrue(anchor.waitForExistence(timeout: 5))
        XCTAssertTrue(anchor.label.contains("Patrick"), anchor.label)
        app.openHomeTab()
        let pending = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'home-request-'")).firstMatch
        XCTAssertTrue(pending.waitForExistence(timeout: 5))
        let id = pending.identifier

        app.terminate()
        app.launchEnvironment["TW_TEST_SWAP_RECIPIENT"] = "1"
        app.launchCalendar()
        selectCalendarChild("Everett", in: app)
        XCTAssertTrue(anchor.label.contains("Patrick"), anchor.label)
        app.openHomeTab()
        let review = app.buttons[id]
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        reveal(review, in: app)
        review.tap()
        tapButton("Counterproposal", in: app)
        XCTAssertEqual(setting("first-parent", in: app), "Alexis")
        pick(weekly, for: "pattern", in: app)
        tapButton("Send counterproposal", in: app)
        XCTAssertFalse(app.buttons["schedule-request-approve"].exists)
        tapButton("schedule-request-close", in: app)
        app.tabBars.buttons["Calendar"].tap()
        XCTAssertTrue(anchor.label.contains("Patrick"), anchor.label)

        app.terminate()
        app.launchEnvironment.removeValue(forKey: "TW_TEST_SWAP_RECIPIENT")
        app.launchCalendar()
        selectCalendarChild("Everett", in: app)
        app.openHomeTab()
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        reveal(review, in: app)
        review.tap()
        tapButton("schedule-request-approve", in: app)
        XCTAssertTrue(app.buttons["accepted-cycle-calendar"].waitForExistence(timeout: 5))
        tapButton("accepted-cycle-calendar", in: app)
        XCTAssertTrue(anchor.label.contains("Alexis"), anchor.label)
        selectCalendarChild("Elijah", in: app)
        XCTAssertTrue(anchor.label.contains("Patrick"), anchor.label)
    }
}
