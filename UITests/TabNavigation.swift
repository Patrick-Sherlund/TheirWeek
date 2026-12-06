import XCTest

extension XCUIApplication {
    /// Calendar-specific scenarios enter through the same tab as a returning parent.
    func launchCalendar() {
        launch()
        let calendar = tabBars.buttons["Calendar"]
        if calendar.waitForExistence(timeout: 4), !calendar.isSelected, calendar.isHittable {
            calendar.tap()
        }
    }

    var dayStayHeadings: XCUIElementQuery {
        descendants(matching: .any).matching(identifier: "calendar-stay-child")
    }

    func openHomeTab() {
        let home = tabBars.buttons["Home"]
        XCTAssertTrue(home.waitForExistence(timeout: 5))
        if !home.isSelected { home.tap() }
        if !buttons["open-settings"].exists { home.tap() }
    }

    func openHomeRequestList() {
        openHomeTab()
        let all = buttons["home-view-all-requests"]
        let feed = scrollViews["home-scroll"]
        // Home retains the previous scroll position when switching tabs. The link can
        // be above the viewport when the parent returns from Calendar.
        for _ in 0..<8 where !all.isHittable && !buttons["open-settings"].isHittable { feed.swipeDown() }
        for _ in 0..<8 where !all.isHittable { feed.swipeUp() }
        XCTAssertTrue(all.isHittable)
        all.tap()
        XCTAssertTrue(navigationBars["Schedule requests"].waitForExistence(timeout: 5))
    }

    /// The stay selector uses segments for two children and a menu for larger families or text.
    func chooseStayChild(_ child: String) {
        let segments = segmentedControls["calendar-stay-child-picker"]
        if segments.exists {
            segments.buttons[child].tap()
            return
        }
        let menu = buttons["calendar-stay-child-picker"]
        XCTAssertTrue(menu.waitForExistence(timeout: 4))
        let content = scrollViews["calendar-day-content"]
        for _ in 0..<5 where !menu.isHittable { content.swipeDown() }
        menu.tap()
        buttons[child].tap()
    }

    func dayAdjustment(for children: String? = nil) -> XCUIElement {
        let actions = buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar-day-adjust-'"))
        if let children {
            return actions.matching(NSPredicate(format: "value == %@", children)).firstMatch
        }
        return actions.firstMatch
    }

    /// Opens the stay containing a recorded handoff. The Calendar child filter stays in effect.
    func openWeeklyHandoffFromDay(on date: String) {
        openWeeklyHandoff(on: date)
    }

    func weekHandoffs(on date: String) -> XCUIElementQuery {
        let close = buttons["calendar-day-close"]
        if close.exists { close.tap() }
        let week = buttons["calendar-mode-week"]
        if !week.isSelected { week.tap() }
        XCTAssertTrue(buttons["week-date-" + date].waitForExistence(timeout: 5))
        return buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "week-handoff-" + date + "-"))
    }

    /// Read the effective transfers from Week, then return to the selected day in Month.
    func weekHandoffLabelsRestoringDay(on date: String) -> [String] {
        let labels = weekHandoffs(on: date).allElementsBoundByIndex.map(\.label)
        buttons["calendar-mode-month"].tap()
        let cell = buttons["calendar-day-" + date]
        for _ in 0..<5 where !cell.isHittable { swipeUp() }
        cell.tap()
        XCTAssertTrue(staticTexts["calendar-day-title"].waitForExistence(timeout: 5))
        return labels
    }

    /// Enter from the main Calendar or its open Day details sheet.
    func openWeeklyHandoff(on date: String) {
        let handoff = weekHandoffs(on: date).firstMatch
        let agenda = scrollViews["week-agenda"]
        for _ in 0..<16 where !handoff.isHittable {
            let fartherDown = !handoff.exists || handoff.frame.midY >= agenda.frame.midY
            let upper = agenda.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            let lower = agenda.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
            (fartherDown ? lower : upper).press(forDuration: 0.04, thenDragTo: fartherDown ? upper : lower,
                                               withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        XCTAssertTrue(handoff.isHittable, handoff.description)
        handoff.tap()
        XCTAssertTrue(navigationBars["Stay details"].waitForExistence(timeout: 5))
    }

    func openFamilySettings() {
        if tabBars.buttons["Settings"].exists {
            // A parent awaiting a family still has the account-only Settings tab.
            tabBars.buttons["Settings"].tap()
            return
        }
        let home = tabBars.buttons["Home"]
        if home.exists, !home.isSelected {
            home.tap()
        }
        if navigationBars["Settings"].exists { return }
        // A previously opened Settings destination can still be on Home's navigation stack.
        if !buttons["open-settings"].exists, home.isSelected { home.tap() }
        buttons["open-settings"].tap()
    }
}
