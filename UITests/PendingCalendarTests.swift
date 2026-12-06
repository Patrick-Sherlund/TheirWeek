import CoreImage
import XCTest

final class PendingCalendarTests: XCTestCase {
    private func calendar(swap: String? = "1", pickup: Bool = true, pickupFromAlexis: Bool = false,
                          recipient: Bool = false, largeText: Bool = false, acceptedCycle: String? = nil,
                          failFirstWithdrawal: Bool = false, calendarNow: String? = nil, stayViaHandoff: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment = [
            "TW_TEST_RUN": UUID().uuidString, "TW_TEST_SKIP_SETUP": "1", "TW_TEST_JOINED_FAMILY": "1",
            "TW_TEST_CALENDAR_NOVEMBER": "1", "TW_TEST_SIBLING_STAY": "pending-swaps"
        ]
        app.launchEnvironment["TW_TEST_CALENDAR_NOW"] = calendarNow
        if stayViaHandoff { app.launchEnvironment["TW_TEST_STAY_VIA_HANDOFF"] = "1" }
        app.launchEnvironment["TW_TEST_PENDING_SWAP"] = swap
        app.launchEnvironment["TW_TEST_ACCEPTED_CYCLE"] = acceptedCycle
        if pickup { app.launchEnvironment["TW_TEST_PENDING_PICKUP"] = pickupFromAlexis ? "outgoing-by-alexis" : "1" }
        if recipient { app.launchEnvironment["TW_TEST_SWAP_RECIPIENT"] = "1" }
        if failFirstWithdrawal { app.launchEnvironment["TW_TEST_FAIL_FIRST_WITHDRAWAL"] = "1" }
        if largeText { app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launchCalendar()
        return app
    }

    private func find(_ prefix: String, in app: XCUIApplication) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<4 where !element.isHittable { app.swipeUp() }
        XCTAssertTrue(element.isHittable, element.debugDescription)
    }

    private func checkWithdrawalConfirmation(_ text: String, in app: XCUIApplication) {
        let confirmation = app.staticTexts["request-withdrawn-confirmation"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        XCTAssertEqual(confirmation.label, text)
        XCTAssertFalse(app.buttons["schedule-request-withdraw"].exists)
        XCTAssertFalse(app.staticTexts["schedule-request-status"].exists)
    }

    private func screenshot(_ name: String, in app: XCUIApplication) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testOutgoingSwapReceiptGroupsChildrenUnderStatusAndKeepsSenderSeparate() throws {
        for largeText in [false, true] {
            let app = calendar(swap: largeText ? "long-name" : "receipt-header", pickup: false, largeText: largeText)
            if !largeText {
                app.openFamilySettings()
                app.buttons["Appearance"].tap()
                app.buttons["Dark"].tap()
                app.buttons["Accent color"].tap()
                app.buttons["Blue"].tap()
                app.tabBars.buttons["Calendar"].tap()
            }
            app.openHomeTab()
            let pending = find("home-request-", in: app).firstMatch
            reveal(pending, in: app)
            if largeText {
                pending.tap()
            } else {
                let id = String(pending.identifier.dropFirst("home-request-".count))
                app.openHomeRequestList()
                XCTAssertTrue(app.navigationBars["Schedule requests"].waitForExistence(timeout: 5))
                let listed = app.buttons["schedule-request-" + id]
                reveal(listed, in: app)
                listed.tap()
                XCTAssertEqual(app.buttons["schedule-request-close"].label, "Close")
            }
            let navigation = app.navigationBars["Swap request"]
            XCTAssertTrue(navigation.waitForExistence(timeout: 5))
            let status = app.staticTexts["schedule-request-status"]
            let children = app.staticTexts["schedule-request-children"]
            let sender = app.staticTexts["schedule-request-sender"]
            XCTAssertEqual(status.label, largeText ? "Waiting for Alexandria-Rosemarie" : "Waiting for Alexis")
            XCTAssertEqual(children.label, "For Everett, Elijah, Jordon & Julio")
            XCTAssertEqual(sender.label, largeText ? "Sent by Patrick · Nov 25" : "Sent by Patrick · Nov 27")
            XCTAssertEqual(status.frame.minX, children.frame.minX, accuracy: 1)
            XCTAssertEqual(sender.frame.minX, status.frame.minX, accuracy: 1)
            XCTAssertLessThanOrEqual(status.frame.maxY, children.frame.minY)
            XCTAssertLessThanOrEqual(app.buttons["swap-review-details"].frame.maxY, sender.frame.minY)
            XCTAssertTrue(app.buttons["schedule-request-close"].isHittable)
            if !largeText {
                let disclosure = app.buttons["swap-review-details"]
                XCTAssertEqual(disclosure.label, "Night-by-night changes")
                XCTAssertEqual(app.staticTexts["swap-review-condition"].label, "If accepted · Nov–Dec 2026")
                XCTAssertEqual(app.staticTexts["swap-review-count-return"].label, "6 nights")
                XCTAssertEqual(app.staticTexts["swap-review-count-cover"].label, "6 nights")
                screenshot("Pending swap - receipt header", in: app)
                reveal(disclosure, in: app)
                disclosure.tap()
                let changes = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'swap-review-night-'"))
                XCTAssertEqual(changes.count, 12)
            }
            app.buttons["schedule-request-close"].tap()
            app.terminate()
        }
    }

    func testCompactTitlesFollowAffectedDatesFromHomeThroughPendingAndHistory() {
        func verifyRows(_ expected: [(kind: String, title: String, scope: String)], in app: XCUIApplication) {
            app.openHomeTab()
            let previews = find("home-request-", in: app)
            XCTAssertTrue(previews.firstMatch.waitForExistence(timeout: 5))
            var records: [(id: String, title: String, subtitle: String)] = []
            for (kind, title, scope) in expected {
                let prefix = kind == "Swap" ? "Night swap, For " : kind + " · "
                let preview = previews.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
                reveal(preview, in: app)
                let homeScope = scope == "4 children" ? "All 4 children" : scope
                if kind == "Swap" {
                    XCTAssertTrue(preview.label.contains("Everett, Elijah, Jordon & Julio"), preview.label)
                    XCTAssertTrue(preview.label.contains("Waiting for Alexis"), preview.label)
                    let legCount = title == "Swap · 12 days" ? "6 nights" : "1 night"
                    XCTAssertEqual(preview.label.components(separatedBy: legCount).count - 1, 2)
                } else {
                    XCTAssertEqual(preview.label, title + ", Waiting for Alexis · " + homeScope)
                }
                records.append((String(preview.identifier.dropFirst("home-request-".count)), title, "Sent to Alexis · " + scope))
            }
            app.openHomeRequestList()
            XCTAssertTrue(app.navigationBars["Schedule requests"].waitForExistence(timeout: 5))
            for record in records {
                let listed = app.buttons["schedule-request-" + record.id]
                reveal(listed, in: app)
                XCTAssertTrue(listed.label.hasPrefix(record.title + ", " + record.subtitle), listed.label)
                XCTAssertTrue(listed.label.hasSuffix("Pending"), listed.label)
                listed.tap()
                if record.title == "Swap · 12 days" {
                    XCTAssertEqual(app.buttons["swap-review-details"].label, "Night-by-night changes")
                }
                app.buttons["schedule-request-withdraw"].tap()
                app.alerts.buttons["Withdraw request"].tap()
                checkWithdrawalConfirmation(record.title.hasPrefix("Swap · ") ? "Swap request withdrawn" : "Pickup request withdrawn", in: app)
                XCTAssertTrue(app.staticTexts["History"].waitForExistence(timeout: 5))
                reveal(listed, in: app)
                XCTAssertTrue(listed.label.hasPrefix(record.title + ", " + record.subtitle), listed.label)
                XCTAssertTrue(listed.label.hasSuffix("Withdrawn"), listed.label)
            }
            app.buttons["schedule-requests-close"].tap()
        }

        let family = calendar(swap: "receipt-header", pickup: true)
        verifyRows([("Swap", "Swap · 12 days", "4 children"),
                    ("Pickup change", "Pickup change · Dec 12", "Everett")], in: family)
        family.terminate()

        let consecutive = calendar(swap: nil, pickup: false)
        consecutive.buttons["calendar-day-2026-11-26"].tap()
        find("calendar-day-adjust-", in: consecutive).firstMatch.tap()
        consecutive.buttons["swap-giving"].tap()
        consecutive.buttons["swap-night-2026-11-26"].tap()
        consecutive.buttons["swap-picker-done"].tap()
        consecutive.buttons["swap-night-2026-11-27"].tap()
        consecutive.buttons["swap-picker-done"].tap()
        XCTAssertEqual(consecutive.staticTexts["swap-review-headline"].label, "1 night for 1 night")
        consecutive.buttons["swap-review-send"].tap()
        verifyRows([("Swap", "Swap · 2 days", "4 children")], in: consecutive)
    }

    func testSameSwapOnBothHomeScreensShowsWhoActsNext() {
        let app = calendar(pickupFromAlexis: true, recipient: true)
        app.openFamilySettings()
        app.buttons["Appearance"].tap()
        app.buttons["Dark"].tap()
        app.buttons["Accent color"].tap()
        app.buttons["Blue"].tap()
        app.tabBars.buttons["Calendar"].tap()
        let firstNight = app.buttons["calendar-day-2026-11-25"]
        firstNight.tap()
        app.buttons["calendar-day-close"].tap()
        app.openHomeTab()
        let previews = find("home-request-", in: app)
        XCTAssertEqual(previews.count, 2)
        let incoming = previews.element(boundBy: 0)
        let outgoing = previews.element(boundBy: 1)
        XCTAssertTrue(incoming.label.hasPrefix("Night swap, For Everett, Elijah, Jordon & Julio"), incoming.label)
        XCTAssertTrue(incoming.label.contains("Waiting for Alexis"), incoming.label)
        XCTAssertTrue(incoming.label.contains("Patrick asks for") && incoming.label.contains("Alexis gets in return"), incoming.label)
        XCTAssertTrue(outgoing.label.hasPrefix("Pickup change · Dec 12"), outgoing.label)
        XCTAssertTrue(outgoing.label.contains("Waiting for Patrick · Everett"), outgoing.label)
        reveal(outgoing, in: app)
        screenshot("Incoming Home request", in: app)
        let swapID = String(incoming.identifier.dropFirst("home-request-".count))
        let pickupID = String(outgoing.identifier.dropFirst("home-request-".count))
        incoming.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.6)).tap()
        let heading = app.staticTexts["schedule-request-status"]
        XCTAssertEqual(heading.label, "Patrick requested a swap")
        XCTAssertEqual(app.staticTexts["swap-review-count-return"].label, "2 nights")
        XCTAssertEqual(app.staticTexts["swap-review-count-cover"].label, "2 nights")
        XCTAssertEqual(app.staticTexts["schedule-request-children"].label, "For Everett, Elijah, Jordon & Julio")
        XCTAssertTrue(app.staticTexts["schedule-request-sender"].label.hasPrefix("Sent by Patrick · "))
        XCTAssertFalse(app.buttons["schedule-request-withdraw"].exists)
        let accept = app.buttons["schedule-request-approve"]
        let decline = app.buttons["schedule-request-decline"]
        XCTAssertEqual(accept.label, "Accept request")
        XCTAssertEqual(decline.label, "Decline request")
        XCTAssertTrue(accept.isHittable && decline.isHittable)
        XCTAssertEqual(accept.frame.width, decline.frame.width, accuracy: 1)
        XCTAssertGreaterThanOrEqual(decline.frame.minY - accept.frame.maxY, 9)
        XCTAssertEqual(accept.frame.minX, decline.frame.minX, accuracy: 1)
        XCTAssertGreaterThanOrEqual(accept.frame.height, 44)
        XCTAssertEqual(app.staticTexts["swap-review-transfer-return"].label, "Patrick gets")
        XCTAssertEqual(app.staticTexts["swap-review-transfer-cover"].label, "Alexis gets")
        XCTAssertEqual(app.staticTexts["swap-review-condition"].label, "If accepted · November 2026")
        let disclosure = app.buttons["swap-review-details"]
        screenshot("Incoming Swap Review", in: app)
        reveal(disclosure, in: app)
        disclosure.tap()
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'swap-review-night-'"))
        XCTAssertEqual(rows.allElementsBoundByIndex.map(\.identifier), [25, 26, 27, 28].map { "swap-review-night-2026-11-" + String($0) })
        app.buttons["schedule-request-close"].tap()
        XCTAssertEqual(previews.count, 2)
        app.tabBars.buttons["Calendar"].tap()
        XCTAssertTrue(firstNight.isSelected)
        app.openHomeRequestList()
        let allSwap = app.buttons["schedule-request-" + swapID]
        let allPickup = app.buttons["schedule-request-" + pickupID]
        XCTAssertTrue(allSwap.label.hasPrefix("Swap · 4 days, From Patrick · 4 children"), allSwap.label)
        XCTAssertTrue(allSwap.label.hasSuffix("Review"), allSwap.label)
        XCTAssertTrue(allPickup.label.hasPrefix("Pickup change · Dec 12, Sent to Patrick · Everett"), allPickup.label)
        XCTAssertTrue(allPickup.label.hasSuffix("Pending"), allPickup.label)
        XCTAssertLessThan(allSwap.frame.minY, allPickup.frame.minY)
        allSwap.tap()
        XCTAssertEqual(heading.label, "Patrick requested a swap")
        app.buttons["schedule-request-close"].tap()
        XCTAssertTrue(app.navigationBars["Schedule requests"].exists)
        app.buttons["schedule-requests-close"].tap()
        app.terminate()
        app.launchEnvironment.removeValue(forKey: "TW_TEST_SWAP_RECIPIENT")
        app.launchCalendar()
        app.openHomeTab()
        XCTAssertEqual(incoming.identifier, "home-request-" + pickupID)
        XCTAssertTrue(incoming.label.contains("From Alexis") && incoming.label.contains("Review"), incoming.label)
        XCTAssertEqual(outgoing.identifier, "home-request-" + swapID)
        XCTAssertTrue(outgoing.label.contains("Waiting for Alexis"), outgoing.label)
        reveal(outgoing, in: app)
        outgoing.tap()
        XCTAssertEqual(heading.label, "Waiting for Alexis")
        XCTAssertTrue(app.buttons["schedule-request-withdraw"].isHittable)
        XCTAssertFalse(accept.exists || decline.exists)
    }

    func testUnequalIncomingSwapRestoresDayAndKeepsActionsReachableAtLargeText() {
        let app = calendar(swap: "unequal", pickup: false, recipient: true, largeText: true)
        let firstNight = app.buttons["calendar-day-2026-11-25"]
        reveal(firstNight, in: app)
        firstNight.tap()
        let contextual = find("calendar-day-pending-", in: app).firstMatch
        let title = app.staticTexts["calendar-day-title"]
        let y = title.frame.minY
        let dayContent = app.scrollViews["calendar-day-content"]
        for _ in 0..<5 where !contextual.isHittable || contextual.frame.midY > dayContent.frame.maxY { dayContent.swipeUp() }
        contextual.tap()
        XCTAssertEqual(app.staticTexts["schedule-request-status"].label, "Patrick requested a swap")
        XCTAssertEqual(app.staticTexts["swap-review-count-cover"].label, "1 night")
        XCTAssertEqual(app.staticTexts["swap-review-count-return"].label, "2 nights")
        XCTAssertEqual(app.buttons["swap-review-details"].label, "Night-by-night changes")
        let accept = app.buttons["schedule-request-approve"]
        let decline = app.buttons["schedule-request-decline"]
        XCTAssertTrue(accept.isHittable && decline.isHittable)
        app.buttons["schedule-request-close"].tap()
        XCTAssertTrue(title.waitForExistence(timeout: 4))
        XCTAssertEqual(title.frame.minY, y, accuracy: 4)
        XCTAssertTrue(contextual.exists)
        XCTAssertTrue(firstNight.isSelected)
        app.buttons["calendar-day-close"].tap()
        let filter = app.buttons["calendar-child-picker"]
        for _ in 0..<4 where !filter.exists { app.swipeDown() }
        XCTAssertEqual(filter.value as? String, "All children")
    }

    private func checkSenderFooter(in app: XCUIApplication, appearance: String) {
        let edit = app.buttons["schedule-request-edit"]
        let withdraw = app.buttons["schedule-request-withdraw"]
        // Read the final tap target after the sheet has finished its native presentation transform.
        for action in [edit, withdraw] {
            let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                action.isHittable && action.frame.height >= 43.99
            }, object: action)
            XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 5), .completed, action.description)
        }
        XCTAssertEqual(edit.frame.width, withdraw.frame.width, accuracy: 1)
        XCTAssertGreaterThanOrEqual(withdraw.frame.minY - edit.frame.maxY, 9)
        XCTAssertEqual(edit.frame.minX, withdraw.frame.minX, accuracy: 1)
        XCTAssertEqual(withdraw.frame.minY - edit.frame.maxY, 10, accuracy: 1)
        screenshot("Sender receipt " + appearance, in: app)
        let disclosure = app.buttons["swap-review-details"]
        reveal(disclosure, in: app)
        disclosure.tap()
        XCTAssertEqual(disclosure.value as? String, "Expanded")
        XCTAssertTrue(withdraw.isHittable)
        disclosure.tap()
    }

    func testTwoHomeRowsReopenTheirOwnRequestAndDayAndStayRestoreContext() throws {
        let app = calendar(calendarNow: "2026-11-25T18:00:00Z", stayViaHandoff: true)
        app.openFamilySettings()
        app.buttons["Appearance"].tap()
        app.buttons["Dark"].tap()
        app.buttons["Accent color"].tap()
        app.buttons["Blue"].tap()
        app.tabBars.buttons["Calendar"].tap()
        app.openHomeTab()
        let previews = find("home-request-", in: app)
        let swap = previews.matching(NSPredicate(format: "label BEGINSWITH 'Night swap'")).firstMatch
        reveal(swap, in: app)
        XCTAssertEqual(previews.count, 2)
        XCTAssertTrue(swap.label.hasPrefix("Night swap"))
        XCTAssertEqual(swap.label.components(separatedBy: "2 nights").count - 1, 2)
        XCTAssertTrue(swap.label.contains("Waiting for Alexis"))
        screenshot("Home with two pending requests", in: app)
        let proposalID = String(swap.identifier.dropFirst("home-request-".count))
        swap.tap()
        XCTAssertEqual(app.staticTexts["schedule-request-status"].label, "Waiting for Alexis")
        XCTAssertEqual(app.staticTexts["schedule-request-sender"].label, "Sent by Patrick · Nov 25")
        XCTAssertEqual(app.buttons["swap-review-details"].label, "Night-by-night changes")
        checkSenderFooter(in: app, appearance: "dark")
        app.buttons["schedule-request-close"].tap()

        let pickup = previews.matching(NSPredicate(format: "label BEGINSWITH 'Pickup change'")).firstMatch
        XCTAssertTrue(pickup.label.contains("Dec 12"))
        XCTAssertTrue(pickup.label.contains("Everett"))
        reveal(pickup, in: app)
        pickup.tap()
        XCTAssertTrue(app.navigationBars["Schedule request"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["swap-review-details"].exists)
        app.buttons["schedule-request-close"].tap()
        app.tabBars.buttons["Calendar"].tap()

        let day = app.buttons["calendar-day-2026-11-25"]
        for _ in 0..<3 where !day.isHittable { app.swipeDown() }
        XCTAssertTrue(day.label.contains("Patrick"))
        day.tap()
        let title = app.staticTexts["calendar-day-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        let dayRow = app.buttons["calendar-day-pending-" + proposalID]
        reveal(dayRow, in: app)
        let dayY = title.frame.minY
        dayRow.tap()
        let back = app.buttons["schedule-request-back"]
        XCTAssertEqual(back.label, "Back to Day")
        XCTAssertEqual(app.buttons["swap-review-details"].label, "Night-by-night changes")
        back.tap()
        XCTAssertEqual(title.frame.minY, dayY, accuracy: 4)
        XCTAssertTrue(title.label.contains("November 25"))

        app.openWeeklyHandoff(on: "2026-11-25")
        let stayBar = app.navigationBars["Stay details"]
        XCTAssertTrue(stayBar.waitForExistence(timeout: 4))
        let stayRow = app.buttons["calendar-stay-pending-" + proposalID]
        reveal(stayRow, in: app)
        let stayY = stayBar.frame.minY
        stayRow.tap()
        XCTAssertEqual(back.label, "Back to Stay")
        XCTAssertEqual(app.buttons["swap-review-details"].label, "Night-by-night changes")
        back.tap()
        XCTAssertEqual(stayBar.frame.minY, stayY, accuracy: 4)
        XCTAssertTrue(stayRow.isHittable)
        app.buttons["calendar-stay-close"].tap()
        app.buttons["calendar-mode-month"].tap()
        XCTAssertTrue(day.isSelected)
        XCTAssertEqual(app.buttons["calendar-child-picker"].value as? String, "All children")
    }

    func testHistoryRemainsAvailableAfterWithdrawingAndDeclining() throws {
        for isRecipient in [false, true] {
            let app = calendar(pickup: false, recipient: isRecipient)
            app.openHomeTab()
            let record = find("home-request-", in: app).firstMatch
            reveal(record, in: app)
            let proposalID = String(record.identifier.dropFirst("home-request-".count))
            record.tap()
            if isRecipient {
                XCTAssertFalse(app.buttons["schedule-request-withdraw"].exists)
                app.buttons["schedule-request-decline"].tap()
            } else {
                checkSenderFooter(in: app, appearance: "light")
                app.buttons["schedule-request-withdraw"].coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.5)).tap()
                app.alerts.buttons["Keep request"].tap()
                XCTAssertEqual(app.staticTexts["schedule-request-status"].label, "Waiting for Alexis")
                app.buttons["schedule-request-withdraw"].tap()
                app.alerts.buttons["Withdraw request"].tap()
            }
            let expected = isRecipient ? "Declined" : "Withdrawn"
            let status = app.staticTexts["schedule-request-status"]
            if isRecipient {
                let updated = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS[c] %@", expected), object: status)
                XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 5), .completed, status.label)
                XCTAssertFalse(app.buttons["schedule-request-withdraw"].exists)
                app.buttons["schedule-request-close"].tap()
            } else {
                checkWithdrawalConfirmation("Swap request withdrawn", in: app)
            }
            XCTAssertEqual(find("home-request-", in: app).count, 0)
            app.tabBars.buttons["Calendar"].tap()
            XCTAssertTrue(app.buttons["calendar-day-2026-11-25"].label.contains("Patrick"))
            XCTAssertTrue(app.buttons["calendar-day-2026-11-27"].label.contains("Alexis"))
            app.openHomeRequestList()
            XCTAssertTrue(app.staticTexts["History"].waitForExistence(timeout: 4))
            let history = app.buttons["schedule-request-" + proposalID]
            XCTAssertTrue(history.label.contains(expected))
            history.tap()
            XCTAssertTrue(status.label.localizedCaseInsensitiveContains(expected))
            XCTAssertFalse(app.buttons["schedule-request-withdraw"].exists)
            let cover = app.descendants(matching: .any)["swap-review-transfer-cover"].firstMatch
            let returns = app.descendants(matching: .any)["swap-review-transfer-return"].firstMatch
            XCTAssertEqual(cover.label, "At the time: Patrick. Proposed: Alexis.")
            XCTAssertEqual(returns.label, "At the time: Alexis. Proposed: Patrick.")
            screenshot("Closed swap " + expected, in: app)
            let disclosure = app.buttons["swap-review-disclosure"]
            reveal(disclosure, in: app)
            disclosure.tap()
            let lastNight = app.descendants(matching: .any)["swap-review-2026-11-28"].firstMatch
            XCTAssertTrue(lastNight.label.contains("At the time: Alexis. Proposed: Patrick."), lastNight.label)
            reveal(lastNight, in: app)
            screenshot("Closed swap " + expected + " individual nights", in: app)
            app.buttons["schedule-request-back"].tap()
            XCTAssertTrue(history.exists)
            app.buttons["schedule-requests-close"].tap()
            app.terminate()
        }
    }

    func testFailedWithdrawalCanBeRetriedFromTheRequestList() {
        let app = calendar(failFirstWithdrawal: true)
        let filter = app.buttons["calendar-child-picker"]
        filter.tap()
        app.buttons["Everett"].tap()
        let filterValue = filter.value as? String
        let selected = app.buttons["calendar-day-2026-11-25"]
        let returnDate = app.buttons["calendar-day-2026-11-27"]
        selected.tap()
        app.buttons["calendar-day-close"].tap()
        XCTAssertTrue(selected.isSelected)
        XCTAssertTrue(selected.label.contains("Patrick"))
        XCTAssertTrue(returnDate.label.contains("Alexis"))
        app.openHomeTab()
        let previews = find("home-request-", in: app)
        let preview = previews.matching(NSPredicate(format: "label BEGINSWITH 'Night swap'")).firstMatch
        reveal(preview, in: app)
        let id = preview.identifier.replacingOccurrences(of: "home-request-", with: "schedule-request-")
        app.openHomeRequestList()
        let request = app.buttons[id]
        reveal(request, in: app)
        XCTAssertTrue(request.label.hasSuffix("Pending"))
        let pendingSection = app.staticTexts["Pending"].firstMatch
        let pendingHeaderBefore = pendingSection.frame
        request.tap()

        let withdraw = app.buttons["schedule-request-withdraw"]
        withdraw.tap()
        app.alerts.buttons["Keep request"].tap()
        XCTAssertTrue(withdraw.isHittable)
        XCTAssertEqual(app.staticTexts["schedule-request-status"].label, "Waiting for Alexis")
        XCTAssertFalse(app.staticTexts["schedule-request-error"].exists)

        withdraw.tap()
        app.alerts.buttons["Withdraw request"].tap()
        let error = app.staticTexts["schedule-request-error"]
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        XCTAssertTrue(error.label.localizedCaseInsensitiveContains("withdraw"))
        XCTAssertFalse(app.staticTexts["request-withdrawn-confirmation"].exists)
        XCTAssertEqual(app.staticTexts["schedule-request-status"].label, "Waiting for Alexis")
        XCTAssertTrue(withdraw.isEnabled && withdraw.isHittable)
        XCTAssertEqual(withdraw.label, "Retry withdrawal")
        withdraw.doubleTap()

        checkWithdrawalConfirmation("Swap request withdrawn", in: app)
        let banner = app.staticTexts["request-withdrawn-confirmation"]
        XCTAssertEqual(banner.frame.midX, app.frame.midX, accuracy: 1)
        XCTAssertGreaterThan(banner.frame.midY, app.frame.midY)
        XCTAssertEqual(pendingSection.frame.minY, pendingHeaderBefore.minY, accuracy: 1)
        XCTAssertTrue(app.navigationBars["Schedule requests"].exists)
        XCTAssertTrue(app.staticTexts["History"].exists)
        XCTAssertEqual(app.buttons.matching(identifier: id).count, 1)
        XCTAssertTrue(request.label.hasSuffix("Withdrawn"))
        let withdrawnSwaps = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'schedule-request-' AND label BEGINSWITH 'Swap · ' AND label ENDSWITH 'Withdrawn'"))
        XCTAssertEqual(withdrawnSwaps.count, 1)
        let pickup = find("schedule-request-", in: app).matching(NSPredicate(format: "label BEGINSWITH 'Pickup change'")).firstMatch
        XCTAssertTrue(pickup.label.hasSuffix("Pending"))
        app.buttons["schedule-requests-close"].tap()
        XCTAssertEqual(previews.count, 1)
        XCTAssertTrue(previews.firstMatch.label.hasPrefix("Pickup change"))
        app.tabBars.buttons["Calendar"].tap()
        for _ in 0..<4 where !filter.isHittable { app.swipeDown() }
        XCTAssertEqual(filter.value as? String, filterValue)
        XCTAssertTrue(selected.isSelected)
        XCTAssertTrue(selected.label.contains("Patrick"))
        XCTAssertTrue(returnDate.label.contains("Alexis"))
    }

    func testWithdrawalRefitsCompactDayAfterThePendingRowDisappears() {
        verifyDayHeightAfterWithdrawal(expandBeforeOpening: false)
    }

    func testWithdrawalRestoresManuallyExpandedDay() {
        verifyDayHeightAfterWithdrawal(expandBeforeOpening: true)
    }

    private func verifyDayHeightAfterWithdrawal(expandBeforeOpening: Bool) {
        let app = calendar(pickup: false)
        let day = app.buttons["calendar-day-2026-11-25"]
        day.tap()
        let title = app.staticTexts["calendar-day-title"]
        let close = app.buttons["calendar-day-close"]
        let pending = find("calendar-day-pending-", in: app).firstMatch
        reveal(pending, in: app)
        let compactY = title.frame.minY
        if expandBeforeOpening {
            let grabber = app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: app.frame.midX, dy: close.frame.minY - 10))
            grabber.press(forDuration: 0.1, thenDragTo: grabber.withOffset(CGVector(dx: 0, dy: -compactY * 0.75)))
            XCTAssertLessThan(title.frame.minY, compactY - 30)
        }
        let originY = title.frame.minY
        pending.tap()
        XCTAssertEqual(app.buttons["schedule-request-back"].label, "Back to Day")
        app.buttons["schedule-request-withdraw"].tap()
        app.alerts.buttons["Withdraw request"].tap()
        checkWithdrawalConfirmation("Swap request withdrawn", in: app)
        XCTAssertTrue(title.label.contains("November 25"))
        XCTAssertFalse(pending.exists)
        let banner = app.staticTexts["request-withdrawn-confirmation"]
        XCTAssertEqual(banner.frame.midX, app.frame.midX, accuracy: 1)
        XCTAssertTrue(app.frame.contains(banner.frame))
        XCTAssertTrue(banner.waitForNonExistence(timeout: 6))
        let returnedY = title.frame.minY
        if expandBeforeOpening {
            XCTAssertEqual(returnedY, originY, accuracy: 4)
        }
        close.tap()
        XCTAssertTrue(day.isSelected)
        if !expandBeforeOpening {
            day.tap()
            XCTAssertTrue(title.waitForExistence(timeout: 5))
            let refitted = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                abs(title.frame.minY - returnedY) <= 4
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [refitted], timeout: 4), .completed,
                           "Day header before withdrawal: \(originY), on return: \(returnedY), on fresh opening: \(title.frame.minY)")
        }
    }

    @MainActor
    func testWithdrawnNightDetailsKeepTheirAssignmentsAfterAnApprovedChange() throws {
        let app = calendar(pickup: false)
        app.openHomeTab()
        let sent = find("home-request-", in: app).firstMatch
        reveal(sent, in: app)
        let swapID = String(sent.identifier.dropFirst("home-request-".count))
        sent.tap()
        app.buttons["schedule-request-withdraw"].tap()
        app.alerts.buttons["Withdraw request"].tap()
        checkWithdrawalConfirmation("Swap request withdrawn", in: app)

        changeEverettsNovember25Overnight(from: "Patrick", to: "Alexis", reviewerIsAlexis: true, in: app)

        app.openHomeRequestList()
        let row = app.buttons["schedule-request-" + swapID]
        reveal(row, in: app)
        row.tap()
        let disclosure = app.buttons["swap-review-disclosure"]
        reveal(disclosure, in: app)
        disclosure.tap()
        let night = app.descendants(matching: .any)["swap-review-2026-11-25"].firstMatch
        XCTAssertTrue(night.label.contains("At the time: Patrick. Proposed: Alexis."), night.label)
        screenshot("Closed swap Withdrawn individual nights after calendar change", in: app)

        #if compiler(>=6.4)
        if #available(iOS 27, *) {
            let voiceOver = XCUIDevice.shared.voiceOverService
            let wasEnabled = voiceOver.isEnabled
            defer {
                if !wasEnabled {
                    do { try voiceOver.disable() } catch { XCTFail(error.localizedDescription) }
                }
            }
            if !wasEnabled { try voiceOver.enable() }
            var speech = [(try? voiceOver.currentSpeech().utterance.lowercased()) ?? ""]
            for _ in 0..<28 {
                if speech.contains(where: { $0.contains("november 25") && $0.contains("at the time") }) &&
                    speech.contains(where: { $0.contains("november 27") && $0.contains("proposed") }) { break }
                speech.append(try voiceOver.moveForward().utterance.lowercased())
            }
            let transcript = speech.joined(separator: "\n")
            let attachment = XCTAttachment(string: transcript)
            attachment.name = "Historical night details VoiceOver"
            attachment.lifetime = .keepAlways
            add(attachment)
            let words = speech.map { $0.split { !$0.isLetter && !$0.isNumber }.joined(separator: " ") }
            XCTAssertTrue(words.contains { $0.contains("november 25") && $0.contains("at the time patrick proposed alexis") }, transcript)
            XCTAssertTrue(words.contains { $0.contains("november 27") && $0.contains("at the time alexis proposed patrick") }, transcript)
        }
        #endif
    }

    private func openAcceptedSwap(_ recordID: String, in app: XCUIApplication) {
        app.openHomeRequestList()
        XCTAssertTrue(app.staticTexts["History"].waitForExistence(timeout: 5))
        let row = app.buttons["schedule-request-" + recordID]
        reveal(row, in: app)
        row.tap()
        XCTAssertEqual(app.staticTexts["schedule-request-status"].label, "Swap accepted")
        XCTAssertEqual(app.buttons["schedule-request-back"].label, "Back to Requests")
        XCTAssertTrue(app.buttons["accepted-swap-calendar"].isHittable)
        XCTAssertFalse(app.buttons["schedule-request-withdraw"].exists || app.buttons["schedule-request-approve"].exists)
        XCTAssertFalse(app.buttons["swap-review-disclosure"].exists || app.staticTexts["In exchange"].exists)
    }

    @discardableResult
    private func acceptSwapInRequestList(in app: XCUIApplication, count: Int) -> String {
        app.openHomeRequestList()
        let record = find("schedule-request-", in: app).matching(NSPredicate(format: "label BEGINSWITH 'Swap'")).firstMatch
        let id = String(record.identifier.dropFirst("schedule-request-".count))
        record.tap()
        app.buttons["schedule-request-approve"].tap()
        let message = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Swap accepted · " + String(count) + " nights updated")).firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 4))
        XCTAssertTrue(app.navigationBars["Schedule requests"].exists)
        XCTAssertTrue(app.staticTexts["History"].exists)
        XCTAssertFalse(app.buttons["accepted-swap-calendar"].exists)
        app.buttons["schedule-requests-close"].tap()
        XCTAssertTrue(app.navigationBars["Schedule requests"].waitForNonExistence(timeout: 3))
        app.tabBars.buttons["Calendar"].tap()
        return id
    }

    private func verifyAcceptedExample(sample: String, assignments: [(String, String)], stripMonths: [String]) {
        let app = calendar(swap: sample, pickup: false, recipient: true)
        app.openFamilySettings()
        app.buttons["Appearance"].tap()
        app.buttons["Dark"].tap()
        app.tabBars.buttons["Calendar"].tap()
        let id = acceptSwapInRequestList(in: app, count: assignments.count)
        for viewer in ["Alexis", "Patrick"] {
            if viewer == "Patrick" {
                app.terminate()
                app.launchEnvironment.removeValue(forKey: "TW_TEST_SWAP_RECIPIENT")
                app.launchCalendar()
            }
            openAcceptedSwap(id, in: app)
            XCTAssertEqual(app.staticTexts["schedule-request-children"].label, "For Everett, Elijah, Jordon, and Julio")
            XCTAssertEqual(app.staticTexts["accepted-swap-participants"].label, "Sent by Patrick · Accepted by Alexis")
            let elements = app.descendants(matching: .any)
            if stripMonths.isEmpty {
                XCTAssertTrue(elements["accepted-swap-list"].firstMatch.exists)
            } else {
                for month in stripMonths {
                    let card = elements["accepted-swap-strip-" + month].firstMatch
                    checkStripBoundaries(card, parents: assignments.filter { $0.0.hasPrefix(month) }.map { $0.1 })
                }
            }
            let nights = elements.matching(NSPredicate(format: "identifier BEGINSWITH 'accepted-night-'")).allElementsBoundByIndex
            XCTAssertEqual(nights.map(\.identifier), assignments.map { "accepted-night-" + $0.0 })
            for (row, assignment) in zip(nights, assignments) {
                XCTAssertTrue(row.label.contains(assignment.1), row.label)
                for name in ["Everett", "Elijah", "Jordon", "Julio"] {
                    XCTAssertTrue(row.label.contains(name), row.label)
                }
            }
            let footer = app.buttons["accepted-swap-calendar"]
            XCTAssertGreaterThanOrEqual(footer.frame.height, 44)
            XCTAssertEqual(footer.frame.midX, app.frame.midX, accuracy: 2)
            screenshot("Accepted " + sample + " " + viewer, in: app)
            if viewer == "Alexis" {
                app.buttons["schedule-request-back"].tap()
                XCTAssertTrue(app.buttons["schedule-request-" + id].exists)
                app.buttons["schedule-requests-close"].tap()
            } else {
                footer.tap()
                XCTAssertTrue(app.buttons["calendar-day-2026-11-25"].isSelected)
                XCTAssertEqual(app.buttons["calendar-child-picker"].value as? String, "All children")
                if sample == "four" {
                    for name in ["Everett", "Elijah", "Jordon", "Julio"] {
                        app.buttons["calendar-child-picker"].tap()
                        app.buttons[name].tap()
                        for (key, owner) in assignments + [("2026-11-29", "Alexis")] {
                            let night = app.buttons["calendar-day-" + key]
                            XCTAssertTrue(night.label.contains(owner), name + " · " + night.label)
                        }
                    }
                }
            }
        }
    }

    private func checkStripBoundaries(_ card: XCUIElement, parents: [String]) {
        XCTAssertTrue(card.exists)
        guard let image = CIImage(image: card.screenshot().image) else {
            XCTFail("Could not read the date strip")
            return
        }
        let scale = image.extent.width / card.frame.width
        let context = CIContext()
        let y = floor(4 * scale)
        func caregiver(at x: CGFloat) -> String {
            var pixel: [UInt8] = [0, 0, 0, 0]
            context.render(image, toBitmap: &pixel, rowBytes: 4,
                           bounds: CGRect(x: x.rounded(), y: y, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            return pixel[2] > pixel[1] ? "Patrick" : "Alexis"
        }
        for index in 1..<parents.count where parents[index - 1] != parents[index] {
            let boundary = image.extent.width * CGFloat(index) / CGFloat(parents.count)
            XCTAssertEqual(caregiver(at: boundary - scale), parents[index - 1])
            XCTAssertEqual(caregiver(at: boundary + scale), parents[index])
        }
    }

    func testAcceptedFourNightStripFromBothAccounts() {
        verifyAcceptedExample(sample: "four", assignments: [
            ("2026-11-25", "Alexis"), ("2026-11-26", "Alexis"), ("2026-11-27", "Patrick"), ("2026-11-28", "Patrick")
        ], stripMonths: ["2026-11"])
    }

    func testAcceptedTenNightStripsFromBothAccounts() {
        verifyAcceptedExample(sample: "ten", assignments: [
            ("2026-11-25", "Alexis"), ("2026-11-26", "Alexis"), ("2026-11-27", "Patrick"),
            ("2026-11-28", "Patrick"), ("2026-11-29", "Patrick"), ("2026-12-02", "Patrick"),
            ("2026-12-03", "Patrick"), ("2026-12-04", "Alexis"), ("2026-12-05", "Alexis"), ("2026-12-06", "Alexis")
        ], stripMonths: ["2026-11", "2026-12"])
    }

    func testAcceptedScatteredNightsFromBothAccounts() {
        verifyAcceptedExample(sample: "scattered", assignments: [
            ("2026-11-25", "Alexis"), ("2026-12-01", "Patrick"), ("2026-12-09", "Alexis"), ("2026-12-18", "Patrick")
        ], stripMonths: [])
    }

    private func openAcceptedCycle(for child: String = "Everett", in app: XCUIApplication) {
        app.openHomeRequestList()
        let row = find("schedule-request-", in: app).matching(NSPredicate(
            format: "label BEGINSWITH 'Schedule change' AND label CONTAINS %@ AND label CONTAINS 'Accepted'", child
        )).firstMatch
        // Legacy cycles in this fixture predate outcome timestamps. A newer
        // decision opens its own month and leaves the undated section collapsed.
        if !row.exists {
            let legacy = app.buttons["schedule-history-month-undated"]
            if legacy.waitForExistence(timeout: 2) {
                reveal(legacy, in: app)
                legacy.tap()
            }
        }
        reveal(row, in: app)
        row.tap()
        XCTAssertEqual(app.staticTexts["schedule-request-status"].label, "Schedule accepted")
        XCTAssertEqual(app.staticTexts["schedule-request-children"].label, "For " + child)
        XCTAssertTrue(app.navigationBars["Schedule change"].exists)
        XCTAssertTrue(app.buttons["accepted-cycle-calendar"].isHittable)
    }

    private func prepareDarkCalendar(in app: XCUIApplication, accent: String = "Blue") {
        app.openFamilySettings()
        app.buttons["Appearance"].tap()
        app.buttons["Dark"].tap()
        app.buttons["Accent color"].tap()
        app.buttons[accent].tap()
        app.tabBars.buttons["Calendar"].tap()
    }

    func testAcceptedMonthsOpenAndCloseIndependently() {
        let app = calendar(swap: nil, pickup: false, recipient: true, acceptedCycle: "months")
        prepareDarkCalendar(in: app, accent: "Plum")
        openAcceptedCycle(for: "Jordon", in: app)
        let november = app.buttons["accepted-month-2026-11"]
        let december = app.buttons["accepted-month-2026-12"]
        let footer = app.buttons["accepted-cycle-calendar"]
        let footerY = footer.frame.minY
        let decemberY = december.frame.minY
        let novemberDates = (25...30).map { "accepted-night-2026-11-" + String($0) }
        let decemberDates = (1...8).map { String(format: "accepted-night-2026-12-%02d", $0) }
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'accepted-night-'"))

        XCTAssertEqual(november.label, "November 2026")
        XCTAssertEqual(december.label, "December 2026")
        XCTAssertEqual(november.value as? String, "6 nights, Expanded")
        XCTAssertEqual(december.value as? String, "8 nights, Collapsed")
        XCTAssertGreaterThanOrEqual(november.frame.height, 44)
        XCTAssertGreaterThan(november.frame.width, app.frame.width * 0.8)
        XCTAssertEqual(rows.allElementsBoundByIndex.map(\.identifier), novemberDates)
        screenshot("November open", in: app)

        december.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.5)).tap()
        XCTAssertEqual(december.frame.minY, decemberY, accuracy: 1)
        XCTAssertEqual(december.value as? String, "8 nights, Expanded")
        XCTAssertEqual(november.value as? String, "6 nights, Expanded")
        XCTAssertEqual(rows.allElementsBoundByIndex.map(\.identifier), novemberDates + decemberDates)
        let caregivers = ["Patrick", "Patrick", "Alexis", "Alexis", "Alexis", "Patrick",
                          "Patrick", "Alexis", "Alexis", "Patrick", "Patrick", "Patrick", "Alexis", "Alexis"]
        for (row, name) in zip(rows.allElementsBoundByIndex, caregivers) {
            XCTAssertTrue(row.label.contains("With " + name) && row.label.contains("Jordon"), row.label)
        }

        november.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        XCTAssertEqual(november.value as? String, "6 nights, Collapsed")
        XCTAssertEqual(december.value as? String, "8 nights, Expanded")
        XCTAssertEqual(rows.allElementsBoundByIndex.map(\.identifier), decemberDates)
        screenshot("December open", in: app)

        december.tap()
        XCTAssertEqual(november.value as? String, "6 nights, Collapsed")
        XCTAssertEqual(december.value as? String, "8 nights, Collapsed")
        XCTAssertEqual(rows.count, 0)
        november.tap()
        XCTAssertEqual(rows.allElementsBoundByIndex.map(\.identifier), novemberDates)
        XCTAssertEqual(december.value as? String, "8 nights, Collapsed")
        XCTAssertEqual(footer.frame.minY, footerY, accuracy: 1)
        footer.tap()
        XCTAssertTrue(app.buttons["calendar-day-2026-11-25"].isSelected)
        XCTAssertEqual(app.buttons["calendar-child-picker"].value as? String, "Jordon")
    }

    func testAcceptedMonthControlsFollowActualSpaceAndTextSize() {
        let app = calendar(swap: nil, pickup: false, acceptedCycle: "months")
        openAcceptedCycle(for: "Julio", in: app)
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'accepted-night-'"))
        let buttons = find("accepted-month-", in: app)
        XCTAssertEqual(buttons.count, 0)
        XCTAssertEqual(rows.count, 3)
        XCTAssertTrue(app.staticTexts["November 2026"].exists && app.staticTexts["December 2026"].exists)
        screenshot("Short receipt", in: app)
        app.buttons["schedule-request-close"].tap()

        openAcceptedCycle(for: "Elijah", in: app)
        XCTAssertEqual(buttons.count, 0)
        XCTAssertEqual(rows.count, 14)
        app.terminate()
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launchCalendar()
        openAcceptedCycle(for: "Julio", in: app)
        XCTAssertEqual(buttons.count, 2)
        XCTAssertEqual(rows.count, 1)
        let december = app.buttons["accepted-month-2026-12"]
        let scroll = app.scrollViews["accepted-cycle-scroll"]
        for _ in 0..<4 where !december.isHittable { scroll.swipeUp() }
        XCTAssertTrue(december.isHittable)
        let y = december.frame.minY
        december.tap()
        XCTAssertEqual(december.frame.minY, y, accuracy: 2)
        XCTAssertEqual(rows.count, 3)
        screenshot("Short receipt at accessibility size", in: app)
        XCTAssertTrue(app.buttons["accepted-cycle-calendar"].isHittable)
    }

    func testAcceptedRecurringHistoryMatchesSwapAgendaAndShowsFullCycle() {
        let swapApp = calendar(swap: "scattered", pickup: false, recipient: true)
        prepareDarkCalendar(in: swapApp)
        let id = acceptSwapInRequestList(in: swapApp, count: 4)
        openAcceptedSwap(id, in: swapApp)
        let swapRow = swapApp.descendants(matching: .any)["accepted-night-2026-12-01"].firstMatch.frame
        let swapHeader = swapApp.staticTexts["December 2026"].firstMatch.frame
        let swapButton = swapApp.buttons["accepted-swap-calendar"].frame
        screenshot("Accepted scattered comparison", in: swapApp)
        swapApp.terminate()

        let app = calendar(swap: nil, pickup: false, recipient: true, acceptedCycle: "1")
        prepareDarkCalendar(in: app)
        openAcceptedCycle(in: app)
        XCTAssertEqual(app.staticTexts["schedule-request-sender"].label, "Sent by Patrick")
        XCTAssertTrue(app.staticTexts["accepted-cycle-pattern"].label.contains("2–2–3"))
        XCTAssertTrue(app.staticTexts["accepted-cycle-pattern"].label.contains("2 weeks"))
        XCTAssertTrue(app.staticTexts["accepted-cycle-handoff"].label.contains("9:00"))
        XCTAssertFalse(app.buttons["View cycle dates"].exists)
        let elements = app.descendants(matching: .any)
        let december = app.buttons["accepted-month-2026-12"]
        if december.exists { december.tap() }
        let nights = elements.matching(NSPredicate(format: "identifier BEGINSWITH 'accepted-night-'")).allElementsBoundByIndex
        let keys = ["2026-11-30"] + (1...13).map { String(format: "2026-12-%02d", $0) }
        let caregivers = ["Patrick", "Patrick", "Alexis", "Alexis", "Patrick", "Patrick", "Patrick",
                          "Alexis", "Alexis", "Patrick", "Patrick", "Alexis", "Alexis", "Alexis"]
        XCTAssertEqual(nights.map(\.identifier), keys.map { "accepted-night-" + $0 })
        for (row, caregiver) in zip(nights, caregivers) {
            XCTAssertTrue(row.label.contains("With " + caregiver) && row.label.contains("Everett"), row.label)
        }
        let cycleRow = elements["accepted-night-2026-12-01"].firstMatch.frame
        XCTAssertEqual(cycleRow.width, swapRow.width, accuracy: 1)
        XCTAssertEqual(cycleRow.height, swapRow.height, accuracy: 1)
        XCTAssertEqual(cycleRow.minX, swapRow.minX, accuracy: 1)
        if !december.exists {
            let cycleHeader = app.staticTexts["December 2026"].firstMatch.frame
            XCTAssertEqual(cycleHeader.minX, swapHeader.minX, accuracy: 1)
            XCTAssertEqual(cycleHeader.height, swapHeader.height, accuracy: 1)
            XCTAssertEqual(cycleRow.minY - cycleHeader.maxY, swapRow.minY - swapHeader.maxY, accuracy: 1)
        }
        let footer = app.buttons["accepted-cycle-calendar"]
        XCTAssertEqual(footer.frame.width, swapButton.width, accuracy: 1)
        XCTAssertEqual(footer.frame.minY, swapButton.minY, accuracy: 1)
        screenshot("Accepted recurring November", in: app)
        let last = elements["accepted-night-2026-12-13"].firstMatch
        let top = footer.frame.minY
        let scroll = app.scrollViews["accepted-cycle-scroll"]
        for _ in 0..<4 where !last.isHittable || last.frame.maxY > top { scroll.swipeUp() }
        XCTAssertLessThanOrEqual(last.frame.maxY, top)
        XCTAssertEqual(footer.frame.minY, top, accuracy: 1)
        screenshot("Accepted recurring December", in: app)
        footer.tap()
        XCTAssertTrue(app.buttons["calendar-day-2026-11-30"].isSelected)
        XCTAssertEqual(app.buttons["calendar-child-picker"].value as? String, "Everett")
    }

    func testAcceptedCycleHistoryAfterOvernightEditAndAtLargeText() {
        let app = calendar(swap: nil, pickup: false, acceptedCycle: "1")
        openAcceptedCycle(in: app)
        app.buttons["accepted-cycle-calendar"].tap()
        let day = app.buttons["calendar-day-2026-11-30"]
        XCTAssertTrue(day.label.contains("Patrick"), day.label)
        day.tap()
        find("calendar-day-adjust-", in: app).firstMatch.tap()
        app.segmentedControls["swap-request-type"].buttons["Change nights"].tap()
        app.buttons["overnight-review"].tap()
        app.buttons["overnight-send"].tap()
        XCTAssertTrue(app.staticTexts["overnight-sent-confirmation"].waitForExistence(timeout: 5))
        app.terminate()
        app.launchEnvironment["TW_TEST_SWAP_RECIPIENT"] = "1"
        app.launchCalendar()
        app.openHomeTab()
        let overnight = find("home-request-", in: app).firstMatch
        reveal(overnight, in: app)
        overnight.tap()
        app.buttons["schedule-request-approve"].tap()
        XCTAssertTrue(app.staticTexts["overnight-accepted-confirmation"].waitForExistence(timeout: 5))
        app.terminate()
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launchCalendar()
        openAcceptedCycle(in: app)
        let footer = app.buttons["accepted-cycle-calendar"]
        let top = footer.frame.minY
        let elements = app.descendants(matching: .any)
        XCTAssertTrue(elements["accepted-night-2026-11-30"].firstMatch.label.contains("With Patrick"))
        let december = app.buttons["accepted-month-2026-12"]
        reveal(december, in: app)
        december.tap()
        let last = elements["accepted-night-2026-12-13"].firstMatch
        for _ in 0..<10 where !last.isHittable || last.frame.maxY > top { app.scrollViews["accepted-cycle-scroll"].swipeUp() }
        XCTAssertTrue(last.isHittable)
        XCTAssertLessThanOrEqual(last.frame.maxY, top)
        XCTAssertEqual(footer.frame.minY, top, accuracy: 1)
        screenshot("Accepted recurring large text", in: app)
        footer.tap()
        XCTAssertTrue(day.isSelected)
        XCTAssertTrue(day.label.contains("Alexis"), day.label)
    }

    func testAcceptedLargeTypeListScrollsAbovePinnedCalendarAction() {
        let app = calendar(swap: "ten", pickup: false, recipient: true, largeText: true)
        let id = acceptSwapInRequestList(in: app, count: 10)
        openAcceptedSwap(id, in: app)
        let elements = app.descendants(matching: .any)
        XCTAssertTrue(elements["accepted-swap-list"].firstMatch.exists)
        let footer = app.buttons["accepted-swap-calendar"]
        let height = footer.frame.minY
        let lastNight = elements["accepted-night-2026-12-06"].firstMatch
        let scroll = app.scrollViews.firstMatch
        for _ in 0..<7 where !lastNight.isHittable || lastNight.frame.midY > height { scroll.swipeUp() }
        XCTAssertTrue(lastNight.isHittable)
        XCTAssertLessThan(lastNight.frame.midY, height)
        XCTAssertEqual(footer.frame.minY, height, accuracy: 2)
        screenshot("Accepted ten large type light", in: app)
        footer.tap()
        XCTAssertTrue(app.buttons["calendar-day-2026-11-25"].isSelected)
    }

    func testAcceptedSwapCalendarJumpTargetsTheAffectedSubsetAndMonth() {
        let app = calendar(swap: "subset", pickup: false, recipient: true)
        let id = acceptSwapInRequestList(in: app, count: 4)
        let filter = app.buttons["calendar-child-picker"]
        for _ in 0..<3 where !filter.isHittable { app.swipeDown() }
        filter.tap()
        app.buttons["Julio"].tap()
        app.buttons["Next month"].tap()
        XCTAssertTrue(app.buttons["calendar-day-2026-12-01"].exists)
        openAcceptedSwap(id, in: app)
        XCTAssertEqual(app.staticTexts["schedule-request-children"].label, "For Everett and Elijah")
        app.buttons["accepted-swap-calendar"].tap()
        let first = app.buttons["calendar-day-2026-11-25"]
        XCTAssertTrue(first.isSelected)
        XCTAssertEqual(filter.value as? String, "Everett and Elijah")
        first.tap()
        XCTAssertEqual(app.dayStayHeadings.firstMatch.value as? String, "For Everett and Elijah")
    }

    func testAcceptedReceiptSurvivesLaterOvernightChange() {
        let app = calendar(pickup: false, recipient: true)
        app.openHomeTab()
        let record = find("home-request-", in: app).firstMatch
        reveal(record, in: app)
        let id = String(record.identifier.dropFirst("home-request-".count))
        record.tap()
        app.buttons["schedule-request-approve"].tap()
        XCTAssertTrue(app.buttons["home-view-all-requests"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["schedule-request-approve"].exists)
        changeEverettsNovember25Overnight(from: "Alexis", to: "Patrick", reviewerIsAlexis: false, in: app)
        openAcceptedSwap(id, in: app)
        let first = app.descendants(matching: .any)["accepted-night-2026-11-25"].firstMatch
        XCTAssertTrue(first.label.contains("Alexis") && first.label.contains("Everett"), first.label)
    }

    private func changeEverettsNovember25Overnight(from originalParent: String, to newParent: String,
                                                  reviewerIsAlexis: Bool, in app: XCUIApplication) {
        app.tabBars.buttons["Calendar"].tap()
        let picker = app.buttons["calendar-child-picker"]
        for _ in 0..<3 where !picker.isHittable { app.swipeDown() }
        picker.tap()
        app.buttons["Everett"].tap()
        let day = app.buttons["calendar-day-2026-11-25"]
        XCTAssertTrue(day.label.contains(originalParent), day.label)
        day.tap()
        find("calendar-day-adjust-", in: app).firstMatch.tap()
        app.segmentedControls["swap-request-type"].buttons["Change nights"].tap()
        app.buttons["overnight-review"].tap()
        app.buttons["overnight-send"].tap()
        XCTAssertTrue(app.staticTexts["overnight-sent-confirmation"].waitForExistence(timeout: 5))
        app.terminate()
        app.launchEnvironment["TW_TEST_SWAP_RECIPIENT"] = reviewerIsAlexis ? "1" : nil
        app.launchCalendar()
        app.openHomeTab()
        let overnight = find("home-request-", in: app).firstMatch
        reveal(overnight, in: app)
        overnight.tap()
        app.buttons["schedule-request-approve"].tap()
        XCTAssertTrue(app.staticTexts["overnight-accepted-confirmation"].waitForExistence(timeout: 5))
        app.tabBars.buttons["Calendar"].tap()
        for _ in 0..<3 where !picker.isHittable { app.swipeDown() }
        picker.tap()
        app.buttons["Everett"].tap()
        XCTAssertTrue(day.label.contains(newParent), day.label)
    }

    func testPendingRequestActionsRemainReachableAtLargeText() throws {
        let app = calendar(largeText: true)
        app.openHomeTab()
        let viewAll = app.buttons["home-view-all-requests"]
        reveal(viewAll, in: app)
        XCTAssertGreaterThanOrEqual(viewAll.frame.height, 44)
        viewAll.tap()
        let row = find("schedule-request-", in: app)
            .matching(NSPredicate(format: "label BEGINSWITH 'Swap'")).firstMatch
        reveal(row, in: app)
        XCTAssertTrue(row.label.contains("Sent to Alexis"))
        XCTAssertTrue(row.label.contains("Pending"))
        XCTAssertGreaterThanOrEqual(row.frame.height, 44)
        row.tap()
        XCTAssertEqual(app.staticTexts["schedule-request-status"].label, "Waiting for Alexis")
        let withdraw = app.buttons["schedule-request-withdraw"]
        let scroll = app.scrollViews["swap-review-scroll"]
        XCTAssertTrue(withdraw.isHittable)
        let footer = withdraw.frame
        scroll.swipeUp()
        XCTAssertTrue(withdraw.isHittable)
        XCTAssertEqual(withdraw.frame.minY, footer.minY, accuracy: 2)
        XCTAssertEqual(footer.width, scroll.frame.width - 40, accuracy: 2)
        XCTAssertGreaterThanOrEqual(footer.height, 50)
        XCTAssertTrue(app.buttons["schedule-request-close"].isHittable)
        app.buttons["schedule-request-back"].tap()
        XCTAssertTrue(row.exists)
        app.buttons["schedule-requests-close"].tap()
    }

    func testLongCaregiverNameUsesAReadableListForConsecutiveNights() {
        let app = calendar(swap: "long-name", pickup: false, recipient: true)
        let id = acceptSwapInRequestList(in: app, count: 4)
        openAcceptedSwap(id, in: app)
        let elements = app.descendants(matching: .any)
        XCTAssertTrue(elements["accepted-swap-list"].firstMatch.exists)
        XCTAssertTrue(elements["accepted-night-2026-11-25"].firstMatch.label.contains("With Alexandria-Rosemarie"))
        XCTAssertFalse(elements["accepted-swap-strip-2026-11"].firstMatch.exists)
    }

    func testGappedSwapShowsOnlyTheDatesAndChildrenItAffects() {
        let app = calendar(swap: "gaps", pickup: false)
        app.openHomeTab()
        let row = find("home-request-", in: app).firstMatch
        reveal(row, in: app)
        XCTAssertTrue(row.label.hasPrefix("Night swap, For Everett"), row.label)
        XCTAssertEqual(row.label.components(separatedBy: "2 nights").count - 1, 2)
        XCTAssertTrue(row.label.contains("Everett"), row.label)
        app.tabBars.buttons["Calendar"].tap()
        let gapDay = app.buttons["calendar-day-2026-11-26"]
        for _ in 0..<3 where !gapDay.isHittable { app.swipeDown() }
        gapDay.tap()
        XCTAssertTrue(app.staticTexts["calendar-day-title"].exists)
        XCTAssertFalse(find("calendar-day-pending-", in: app).firstMatch.exists)
        XCTAssertTrue(app.dayStayHeadings.firstMatch.exists)
        app.buttons["calendar-day-close"].tap()
    }
}

extension PendingCalendarTests {
    @MainActor
    private func openHistory(pending: Bool = false, largeText: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        let family = UUID()
        app.launchEnvironment = [
            "TW_TEST_RUN": family.uuidString, "TW_TEST_SKIP_SETUP": "1", "TW_TEST_JOINED_FAMILY": "1",
            "TW_TEST_CALENDAR_NOVEMBER": "1", "TW_TEST_SIBLING_STAY": "pending-swaps",
            "TW_TEST_REQUEST_HISTORY": pending ? "undated" : "dated",
            "TW_TEST_CALENDAR_NOW": "2026-11-28T05:20:00Z"
        ]
        if pending { app.launchEnvironment["TW_TEST_PENDING_PICKUP"] = "outgoing-by-alexis" }
        app.launchArguments = ["-UIPreferredContentSizeCategoryName",
                               largeText ? UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue : UIContentSizeCategory.large.rawValue]
        for suffix: UInt8 in [1, 3] {
            var bytes = family.uuid
            bytes.15 ^= suffix
            let key = "-appearance." + UUID(uuid: bytes).uuidString.lowercased()
            app.launchArguments += [key + ".mode", "Dark", key + ".dark", "blue"]
        }
        app.launchCalendar()
        app.openHomeRequestList()
        XCTAssertTrue(app.navigationBars["Schedule requests"].waitForExistence(timeout: 5))
        return app
    }

    @MainActor
    private func chooseFilter(_ row: String, _ option: String, in app: XCUIApplication) {
        app.buttons["history-filter-" + row].tap()
        app.buttons[option].tap()
        XCTAssertTrue(app.buttons["history-filter-apply"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func historyScreenshot(_ name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testHistoryGroupsAtResolutionAndFiltersResolvedRequestsReachedFromHome() {
        let app = openHistory()
        let november = app.buttons["schedule-history-month-2026-11"]
        let october = app.buttons["schedule-history-month-2026-10"]
        let september = app.buttons["schedule-history-month-2026-09"]
        let filter = app.buttons["schedule-history-filter"]
        let nov27 = app.staticTexts["schedule-history-day-2026-11-27"]
        let nov25 = app.staticTexts["schedule-history-day-2026-11-25"]
        let rowQuery = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'schedule-request-'"))
        let swap12 = rowQuery.matching(NSPredicate(format: "label BEGINSWITH 'Swap · 12 days'"))
        let swap4 = rowQuery.matching(NSPredicate(format: "label BEGINSWITH 'Swap · 4 days'")).firstMatch
        func checkCount(_ month: XCUIElement, _ count: Int) {
            let description = month.label + " " + (month.value as? String ?? "")
            XCTAssertTrue(description.contains("\(count) requests"), description)
        }
        checkCount(november, 4)
        checkCount(october, 3)
        checkCount(september, 2)
        XCTAssertEqual(swap12.count, 1)
        XCTAssertFalse(app.buttons["schedule-history-month-2026-12"].exists)
        XCTAssertEqual(nov27.label, "Resolved Nov 27")
        XCTAssertEqual(nov25.label, "Resolved Nov 25")
        XCTAssertLessThan(nov27.frame.minY, nov25.frame.minY)
        XCTAssertFalse(app.staticTexts["schedule-history-day-2026-10-21"].exists)
        historyScreenshot("01-default-history", in: app)

        filter.tap()
        chooseFilter("outcome", "Accepted", in: app)
        chooseFilter("child", "Everett", in: app)
        historyScreenshot("02-filter-choices", in: app)
        app.buttons["history-filter-apply"].tap()
        XCTAssertEqual(filter.value as? String, "2 active filters")
        checkCount(november, 2)
        XCTAssertFalse(october.exists || september.exists)
        XCTAssertEqual(swap12.count, 0)
        XCTAssertTrue(swap4.label.contains("4 children"))
        XCTAssertTrue(rowQuery.matching(NSPredicate(format: "label CONTAINS 'Everett' AND label BEGINSWITH 'Schedule change'")).firstMatch.exists)
        historyScreenshot("03-filtered-history", in: app)
        swap4.tap()
        XCTAssertEqual(app.staticTexts["schedule-request-status"].label, "Swap accepted")
        app.buttons["schedule-request-back"].tap()
        XCTAssertTrue(swap4.isHittable)
        XCTAssertEqual(filter.value as? String, "2 active filters")

        filter.tap()
        app.buttons["history-filter-reset"].tap()
        app.buttons["history-filter-cancel"].tap()
        checkCount(november, 2)
        XCTAssertEqual(filter.value as? String, "2 active filters")
        filter.tap()
        app.buttons["history-filter-reset"].tap()
        app.buttons["history-filter-apply"].tap()
        checkCount(november, 4)
        october.tap()
        XCTAssertTrue(nov27.exists)
        let oct21 = app.staticTexts["schedule-history-day-2026-10-21"]
        XCTAssertTrue(oct21.exists)
        november.tap()
        XCTAssertFalse(nov27.exists)
        XCTAssertTrue(oct21.exists)
        XCTAssertTrue(rowQuery.matching(NSPredicate(format: "label BEGINSWITH 'Schedule change' AND label CONTAINS 'Jordon'")).firstMatch.exists)
        XCTAssertTrue(rowQuery.matching(NSPredicate(format: "label BEGINSWITH 'Schedule change' AND label CONTAINS 'Elijah'")).firstMatch.exists)
        november.tap()
        reveal(september, in: app)
        september.tap()
        let septemberRow = rowQuery.matching(NSPredicate(format: "label BEGINSWITH 'Overnight change'")).firstMatch
        reveal(septemberRow, in: app)
        let rowTop = septemberRow.frame.minY
        septemberRow.tap()
        XCTAssertTrue(app.buttons["schedule-request-back"].waitForExistence(timeout: 5))
        app.buttons["schedule-request-back"].tap()
        XCTAssertTrue(septemberRow.isHittable)
        XCTAssertEqual(septemberRow.frame.minY, rowTop, accuracy: 2)
        XCTAssertTrue(oct21.exists)
    }

    @MainActor
    func testPendingReceiptStaysActionableWithNoHistoryMatchesAndLegacyDateIsUnavailable() {
        let app = openHistory(pending: true)
        let pending = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Pickup change' AND label CONTAINS 'Review'")).firstMatch
        let filter = app.buttons["schedule-history-filter"]
        let undated = app.buttons["schedule-history-month-undated"]
        reveal(undated, in: app)
        undated.tap()
        let legacy = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Pickup change · Oct 29'")).firstMatch
        reveal(legacy, in: app)
        XCTAssertTrue(legacy.label.contains("Withdrawn"))
        for _ in 0..<4 where !filter.isHittable { app.swipeDown() }
        filter.tap()
        chooseFilter("type", "Pickup change", in: app)
        chooseFilter("outcome", "Accepted", in: app)
        chooseFilter("child", "Everett", in: app)
        app.buttons["history-filter-apply"].tap()
        XCTAssertEqual(filter.value as? String, "3 active filters")
        XCTAssertTrue(app.staticTexts["No matching requests"].exists)
        XCTAssertFalse(undated.exists)
        XCTAssertTrue(pending.isHittable)
        XCTAssertTrue(pending.label.contains("From Alexis") && pending.label.contains("Elijah"), pending.label)
        pending.tap()
        XCTAssertTrue(app.buttons["schedule-request-approve"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["schedule-request-approve"].isEnabled)
        app.buttons["schedule-request-back"].tap()
        XCTAssertTrue(app.staticTexts["No matching requests"].exists)
        app.buttons["schedule-history-clear"].tap()
        XCTAssertTrue(app.staticTexts["schedule-history-day-2026-11-27"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["No matching requests"].exists)
        XCTAssertTrue(pending.isHittable)
    }

    @MainActor
    func testHistoryAndStagedFiltersAtMaximumDynamicType() throws {
        let app = openHistory(largeText: true)
        let filter = app.buttons["schedule-history-filter"]
        let month = app.buttons["schedule-history-month-2026-11"]
        XCTAssertTrue(month.isHittable)
        XCTAssertTrue(filter.isHittable)
        XCTAssertGreaterThanOrEqual(month.frame.height, 44)
        try app.performAccessibilityAudit(for: [.sufficientElementDescription])
        filter.tap()
        chooseFilter("outcome", "Accepted", in: app)
        let child = app.buttons["history-filter-child"]
        reveal(child, in: app)
        chooseFilter("child", "Everett", in: app)
        let apply = app.buttons["history-filter-apply"]
        XCTAssertTrue(apply.isHittable)
        XCTAssertLessThanOrEqual(apply.frame.maxY, app.frame.maxY)
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .textClipped])
        apply.tap()
        XCTAssertEqual(filter.value as? String, "2 active filters")
        let swap = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Swap · 4 days'")).firstMatch
        reveal(swap, in: app)
        XCTAssertTrue(swap.label.contains("Sent to Alexis") && swap.label.contains("Accepted"), swap.label)
    }

    #if compiler(>=6.4)
    @MainActor
    func testVoiceOverReadsHistoryDisclosureResolvedDateAndStagedFilterValues() throws {
        guard #available(iOS 27, *) else { throw XCTSkip("VoiceOver automation requires iOS 27.") }
        let app = openHistory()
        let service = XCUIDevice.shared.voiceOverService
        let initiallyEnabled = service.isEnabled
        addTeardownBlock { @MainActor in
            if !initiallyEnabled && service.isEnabled { try service.disable() }
        }
        if !initiallyEnabled { try service.enable() }
        func focus(_ element: XCUIElement) throws -> String {
            element.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap()
            return try service.currentSpeech().utterance.lowercased()
        }
        let description = try focus(app.buttons["schedule-history-month-2026-11"])
        XCTAssertTrue(description.contains("november 2026") && description.contains("4 requests") && description.contains("expanded"), description)
        let heading = try focus(app.staticTexts["schedule-history-day-2026-11-27"])
        XCTAssertTrue(heading.contains("resolved") && heading.contains("27"), heading)
        let swap = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Swap · 12 days'")).firstMatch
        let receipt = try focus(swap)
        XCTAssertTrue(receipt.contains("12 days") && receipt.contains("sent to alexis") && receipt.contains("withdrawn"), receipt)
        let filter = app.buttons["schedule-history-filter"]
        XCTAssertTrue(try focus(filter).contains("filter"))
        filter.doubleTap()
        let outcome = app.buttons["history-filter-outcome"]
        XCTAssertTrue(outcome.waitForExistence(timeout: 5))
        let value = try focus(outcome)
        XCTAssertTrue(value.contains("outcome") && value.contains("all outcomes"), value)
        outcome.doubleTap()
        let accepted = app.buttons["Accepted"]
        XCTAssertTrue(accepted.waitForExistence(timeout: 5))
        XCTAssertTrue(try focus(accepted).contains("accepted"))
        accepted.doubleTap()
        XCTAssertTrue(outcome.waitForExistence(timeout: 5))
        let staged = try focus(outcome)
        XCTAssertTrue(staged.contains("outcome") && staged.contains("accepted"), staged)
        let apply = app.buttons["history-filter-apply"]
        XCTAssertTrue(try focus(apply).contains("apply filters"))
        apply.doubleTap()
        XCTAssertTrue(filter.waitForExistence(timeout: 5))
        let committed = try focus(filter)
        XCTAssertTrue(committed.contains("1 active filter"), committed)
    }
    #endif
}
