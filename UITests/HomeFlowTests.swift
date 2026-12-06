import XCTest

@MainActor
final class HomeFlowTests: XCTestCase {
    private func launch(_ scenario: String = "shared", family: UUID = UUID(), alexis: Bool = false,
                        now: String? = nil, appearance: String? = nil,
                        size: UIContentSizeCategory = .large, failFirstSwap: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment = ["TW_TEST_RUN": family.uuidString, "TW_TEST_JOINED_FAMILY": "1",
                                 "TW_TEST_SIBLING_STAY": "weekly-agenda", "TW_TEST_SKIP_SETUP": "1",
                                 "TW_TEST_HOME_CASE": scenario, "TW_TEST_SWAP_RECIPIENT": alexis ? "1" : "0",
                                 "TW_TEST_CALENDAR_NOVEMBER": "1",
                                 "TW_TEST_CALENDAR_NOW": now ?? (scenario == "quiet" ? "2026-11-28T19:00:00Z" : "2026-11-27T17:00:00Z")]
        if failFirstSwap { app.launchEnvironment["TW_TEST_FAIL_FIRST_SWAP"] = "1" }
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", size.rawValue]
        if let appearance {
            for suffix: UInt8 in [1, 3] {
                var bytes = family.uuid
                bytes.15 ^= suffix
                let key = "-appearance." + UUID(uuid: bytes).uuidString.lowercased()
                let cardFixture = scenario.hasPrefix("card-") || scenario.hasPrefix("night-swap-") || scenario == "events-reference"
                app.launchArguments += [key + ".mode", appearance, key + ".dark", cardFixture ? "blue" : "ember",
                                        key + ".light", cardFixture ? "blue" : "plum"]
            }
        }
        app.launch()
        XCTAssertTrue(app.buttons["home-view-all-requests"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.tabBars.buttons["Home"].isSelected)
        return app
    }

    private func buttons(_ prefix: String, _ app: XCUIApplication, label: String? = nil) -> XCUIElementQuery {
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
        guard let label else { return rows }
        return rows.matching(NSPredicate(format: "label CONTAINS[c] %@", label))
    }

    private func custodyElements(_ prefix: String, _ app: XCUIApplication) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
    }

    private func labels(_ prefix: String, _ app: XCUIApplication) -> [String] {
        custodyElements(prefix, app).allElementsBoundByIndex.map {
            $0.label.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
        }
    }

    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func tap(_ element: XCUIElement, _ app: XCUIApplication) {
        XCTAssertTrue(element.waitForExistence(timeout: 5))
        for _ in 0..<4 where !element.isHittable { app.swipeUp() }
        XCTAssertTrue(element.isHittable, element.description)
        element.tap()
    }

    private func returnToHome(_ app: XCUIApplication) {
        let close = app.buttons["schedule-request-close"]
        if close.waitForExistence(timeout: 2) { tap(close, app) }
        XCTAssertTrue(app.buttons["home-view-all-requests"].waitForExistence(timeout: 5))
    }

    private func checkEventsLayout(_ app: XCUIApplication, lastItem: XCUIElement) {
        let headings = app.staticTexts.matching(identifier: "Events")
        XCTAssertEqual(headings.count, 1)
        let heading = headings.firstMatch.frame
        let requests = app.staticTexts["Schedule requests"].frame
        let activity = app.staticTexts["Recent activity"].frame
        XCTAssertEqual(heading.minX, requests.minX, accuracy: 1)
        XCTAssertEqual(heading.minX, activity.minX, accuracy: 1)
        XCTAssertEqual(heading.height, requests.height, accuracy: 1)
        XCTAssertLessThan(requests.maxY, heading.minY)
        XCTAssertLessThan(heading.maxY, lastItem.frame.minY)
        let historyLink = app.buttons["home-view-all-activity"]
        let nextSectionTop = historyLink.exists ? min(activity.minY, historyLink.frame.minY) : activity.minY
        XCTAssertEqual(nextSectionTop - lastItem.frame.maxY, 20, accuracy: 4)
    }

    func testRecipientReadsOnceAcrossRelaunchAndAcceptsSharedSwap() {
        let family = UUID()
        var app = launch(family: family)
        let incoming = buttons("home-request-", app, label: "Night swap").firstMatch
        let outgoing = buttons("home-request-", app, label: "Pickup change").firstMatch
        XCTAssertEqual(incoming.value as? String, "Unread")
        XCTAssertTrue(outgoing.exists)
        XCTAssertEqual(custodyElements("home-custody-group-", app).count, 1)
        let disclosure = app.buttons["home-week-disclosure"]
        disclosure.tap()
        XCTAssertTrue(labels("home-pickup-", app).contains { $0.contains("To Alexis, For ") })
        disclosure.tap()
        capture("01-home", app)
        tap(incoming, app)
        XCTAssertTrue(app.buttons["schedule-request-approve"].waitForExistence(timeout: 7))
        XCTAssertFalse(app.buttons["schedule-request-withdraw"].exists)
        tap(app.buttons["schedule-request-close"], app)
        XCTAssertNotEqual(incoming.value as? String, "Unread")
        app.terminate()
        app = launch(family: family)
        let read = buttons("home-request-", app, label: "Night swap").firstMatch
        XCTAssertNotEqual(read.value as? String, "Unread")
        let requestID = String(read.identifier.dropFirst("home-request-".count))
        tap(read, app)
        tap(app.buttons["schedule-request-approve"], app)
        returnToHome(app)
        XCTAssertFalse(app.buttons["home-request-" + requestID].exists)
        tap(app.buttons["home-activity-" + requestID], app)
        XCTAssertTrue(app.buttons["schedule-request-close"].waitForExistence(timeout: 5))
        tap(app.buttons["schedule-request-close"], app)
        app.terminate()
        app = launch(family: family, alexis: true)
        XCTAssertFalse(app.buttons["home-request-" + requestID].exists)
        XCTAssertTrue(app.buttons["home-activity-" + requestID].exists)
    }

    func testPendingSwapOpensFromHomeAndIsAbsentFromBothCalendarModes() {
        let app = launch("compact-quiet", now: "2026-11-29T19:00:00Z")
        let request = buttons("home-request-", app).firstMatch
        XCTAssertEqual(request.label, "Night swap, For Everett & Elijah, Waiting for Alexis, Patrick asks for, Nov 30–Dec 1, 2 nights, Alexis gets in return, Dec 2–3, 2 nights")
        let id = String(request.identifier.dropFirst("home-request-".count))

        tap(app.buttons["home-view-all-requests"], app)
        tap(app.buttons["schedule-request-" + id], app)
        XCTAssertTrue(app.buttons["schedule-request-withdraw"].waitForExistence(timeout: 5))
        tap(app.buttons["schedule-request-close"], app)
        XCTAssertTrue(request.waitForExistence(timeout: 5))
        checkCalendarWithoutRequests(app)
    }

    func testEmptyRequestsLeaveNoSectionInEitherCalendarMode() {
        let app = launch("unscheduled", now: "2026-11-29T19:00:00Z")
        XCTAssertTrue(app.staticTexts["No open requests"].exists)
        XCTAssertEqual(app.buttons["home-view-all-requests"].label, "View all (0)")
        tap(app.buttons["home-view-all-requests"], app)
        XCTAssertTrue(app.staticTexts["No schedule requests yet"].waitForExistence(timeout: 5))
        tap(app.buttons["schedule-requests-close"], app)
        checkCalendarWithoutRequests(app)
    }

    private func checkCalendarWithoutRequests(_ app: XCUIApplication) {
        app.tabBars.buttons["Calendar"].tap()
        for mode in ["month", "week"] {
            tap(app.buttons["calendar-mode-" + mode], app)
            if mode == "month" {
                XCTAssertTrue(app.buttons["calendar-day-2026-11-30"].waitForExistence(timeout: 5))
            } else {
                let agenda = app.scrollViews["week-agenda"]
                let first = agenda.buttons["week-heading-2026-11-29"]
                XCTAssertTrue(first.waitForExistence(timeout: 5))
                XCTAssertEqual(buttons("week-heading-", app).count, 7)
                XCTAssertFalse(buttons("week-pending-", app).firstMatch.exists)
                XCTAssertEqual(first.frame.minY - agenda.frame.minY, 10, accuracy: 2)
            }
            XCTAssertFalse(app.staticTexts["Schedule requests"].exists)
            XCTAssertFalse(app.buttons["calendar-requests-all"].exists)
            XCTAssertFalse(buttons("calendar-pending-", app).firstMatch.exists)
            XCTAssertFalse(app.staticTexts["No schedule requests yet"].exists)
        }
    }

    func testSplitCustodyShowsChildrenUnderTheirCurrentParent() {
        let app = launch("split")
        let groups = labels("home-custody-group-", app)
        XCTAssertEqual(groups.count, 2)
        XCTAssertTrue(groups.contains { $0.contains("Alexis") && $0.contains("Jordon") && $0.contains("Julio") }, "\(groups)")
        XCTAssertFalse(buttons("home-stay-", app).firstMatch.exists)
        XCTAssertFalse(buttons("home-handoff-", app).firstMatch.exists)
        capture("02-split", app)
    }

    func testApprovedHomeCustodyCards() throws {
        let tuesday = "Tuesday, December 1, 2026, 9:00 AM, To Alexis, For "
        let wednesday = "Wednesday, December 2, 2026, 9:00 AM, To Patrick, For "
        let scenarios: [(name: String, groups: [String], strips: [String], pickups: [String])] = [
            ("card-shared-one", ["With Alexis, Everett"], ["PAAPPPA"], [wednesday + "Everett"]),
            ("card-shared-two", ["With Patrick, Everett & Elijah"], ["PPAAPPP"], [tuesday + "Everett & Elijah"]),
            ("card-shared-three", ["With Alexis, Everett, Elijah & Avery"], ["PAAPPPA"], [wednesday + "Everett, Elijah & Avery"]),
            ("card-split-two", ["With Alexis, Everett", "With Patrick, Elijah"], ["PAAPPPA", "PPAAPPP"],
             [tuesday + "Elijah", wednesday + "Everett"]),
            ("card-split-three", ["With Alexis, Everett & Avery", "With Patrick, Elijah"], ["PAAPPPA", "PPAAPPP", "PAAPPAA"],
             [tuesday + "Elijah", wednesday + "Everett & Avery"])
        ]
        for scenario in scenarios {
            let app = launch(scenario.name, now: "2026-11-30T22:16:00Z", appearance: "Dark")
            let elements = app.descendants(matching: .any)
            let card = elements["home-custody-card"]
            XCTAssertTrue(card.waitForExistence(timeout: 5))
            app.buttons["home-week-disclosure"].tap()
            capture(scenario.name, app)
            XCTAssertEqual(labels("home-custody-group-", app), scenario.groups)
            XCTAssertEqual(labels("home-pickup-", app), scenario.pickups)
            let pickups = custodyElements("home-pickup-", app).allElementsBoundByIndex
            for section in ["today", "later"] {
                let rows = custodyElements("home-pickup-" + section + "-", app).allElementsBoundByIndex
                let heading = app.staticTexts["home-" + section + "-pickup-heading"]
                XCTAssertEqual(heading.exists, !rows.isEmpty)
                guard !rows.isEmpty else { continue }
                XCTAssertEqual(heading.label, rows.count == 1 ? "Next pickup" : "Next pickups")
                for pickup in rows {
                    XCTAssertEqual(pickup.descendants(matching: .any).count, 0, "Read each pickup as one element.")
                    XCTAssertEqual(pickup.frame.minX, heading.frame.minX, accuracy: 1)
                    XCTAssertGreaterThanOrEqual(pickup.frame.height, 46 - 0.5)
                }
                for (first, second) in zip(rows, rows.dropFirst()) {
                    XCTAssertEqual(second.frame.minY - first.frame.maxY, 12, accuracy: 1)
                }
            }
            let legend = labels("home-custody-legend-", app)
            XCTAssertEqual(legend, ["Patrick", "Alexis"])
            var cells = [any XCUIElementSnapshot]()
            func collectCells(_ element: any XCUIElementSnapshot) {
                if element.identifier.hasPrefix("home-custody-date-") { cells.append(element) }
                for child in element.children { collectCells(child) }
            }
            collectCells(try card.snapshot())
            let swatchLabel = custodyElements("home-custody-legend-", app).firstMatch.frame
            let dimensions = XCTAttachment(string: """
                Display width \(app.frame.width) pt
                Card \(card.frame)
                Legend entry \(swatchLabel)
                Pickups \(pickups.map(\.frame))
                Week strips \(cells.map { $0.frame })
                """)
            dimensions.name = scenario.name + " layout frames"
            dimensions.lifetime = .keepAlways
            add(dimensions)
            let range = elements["home-custody-week-title"].label
            XCTAssertTrue(range.contains("Sunday, November 29, 2026") && range.contains("Saturday, December 5, 2026"), range)
            XCTAssertEqual(cells.count, 7 * scenario.strips.count)
            for (index, cell) in cells.enumerated() {
                let code = Array(scenario.strips[index / 7])[index % 7]
                let owner = code == "P" ? "Patrick" : "Alexis"
                XCTAssertTrue(cell.label.contains(owner), cell.label)
                XCTAssertTrue(cell.label.contains(["Everett", "Elijah", "Avery"][index / 7]), cell.label)
                if index % 7 == 1 {
                    XCTAssertTrue(cell.label.localizedCaseInsensitiveContains("today"), cell.label)
                }
                if index > 0, index % 7 != 0 {
                    XCTAssertEqual(cells[index - 1].frame.maxX, cell.frame.minX, accuracy: 1)
                    XCTAssertEqual(cells[index - 1].frame.width, cell.frame.width, accuracy: 1)
                }
            }
            let narrow = app.frame.width <= 369
            let inset: CGFloat = narrow ? 12 : 16
            let padding: CGFloat = 16
            let names: CGFloat = scenario.strips.count > 1 ? (narrow ? 54 : 64) : 0
            XCTAssertEqual(card.frame.minX - app.frame.minX, inset, accuracy: 1)
            XCTAssertEqual(app.frame.maxX - card.frame.maxX, inset, accuracy: 1)
            XCTAssertEqual(card.frame.minY - elements["home-date"].frame.maxY, 20, accuracy: 1)
            XCTAssertEqual(app.staticTexts["Schedule requests"].frame.minY - card.frame.maxY, 24, accuracy: 1)
            XCTAssertGreaterThanOrEqual(app.buttons["home-view-all-requests"].frame.height, 44 - 0.001)
            XCTAssertEqual(cells[0].frame.minX - card.frame.minX, padding + names, accuracy: 1)
            XCTAssertEqual(card.frame.maxX - cells[6].frame.maxX, padding, accuracy: 1)
            for strip in 0..<scenario.strips.count {
                let first = cells[strip * 7]
                XCTAssertEqual(first.frame.height, 27, accuracy: 1)
                if strip > 0 { XCTAssertEqual(first.frame.minY - cells[(strip - 1) * 7].frame.maxY, 6, accuracy: 1) }
            }
            XCTAssertFalse(buttons("home-stay-", app).firstMatch.exists)
            XCTAssertFalse(buttons("home-handoff-", app).firstMatch.exists)
            XCTAssertEqual(card.buttons.count, 1)
            XCTAssertTrue(card.buttons["home-week-disclosure"].exists)
            app.terminate()
        }
    }

    func testApprovedHomeCustodyCardLightAndLargeText() {
        let light = launch("card-split-two", now: "2026-11-30T22:16:00Z", appearance: "Light")
        light.buttons["home-week-disclosure"].tap()
        XCTAssertEqual(custodyElements("home-custody-date-", light).count, 14)
        capture("card-split-two-light", light)
        light.terminate()
        let large = launch("card-split-three", now: "2026-11-30T22:16:00Z", appearance: "Dark", size: .accessibilityExtraLarge)
        large.buttons["home-week-disclosure"].tap()
        let cells = custodyElements("home-custody-date-", large).allElementsBoundByIndex
        XCTAssertEqual(cells.count, 21)
        XCTAssertGreaterThan(cells[0].frame.height, 27)
        XCTAssertTrue(labels("home-custody-group-", large).contains { $0.contains("Everett & Avery") })
        capture("card-split-three-large-type", large)
        let pickups = custodyElements("home-pickup-", large).allElementsBoundByIndex
        XCTAssertEqual(pickups.count, 2)
        revealPickup(pickups[0], in: large)
        XCTAssertTrue(pickups[0].isHittable)
        revealPickup(pickups[1], in: large)
        XCTAssertTrue(pickups[1].isHittable)
        capture("card-split-three-large-type-pickups", large)
    }

    func testSeparatePickupsFitAboveHomeTabBar() {
        let app = launch("card-split-three", now: "2026-11-30T22:16:00Z", appearance: "Dark")
        app.buttons["home-week-disclosure"].tap()
        let pickups = custodyElements("home-pickup-", app).allElementsBoundByIndex
        XCTAssertEqual(pickups.count, 2)
        XCTAssertTrue(app.staticTexts["home-today-pickup-heading"].isHittable)
        XCTAssertTrue(pickups[0].isHittable)
        revealPickup(pickups[1], in: app)
        XCTAssertTrue(app.staticTexts["home-later-pickup-heading"].isHittable)
        XCTAssertTrue(pickups[1].isHittable)
        capture("pickup-compact", app)
    }

    private func revealPickup(_ pickup: XCUIElement, in app: XCUIApplication) {
        let scroll = app.scrollViews["home-scroll"]
        let start = scroll.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.6))
        let footer = app.tabBars.firstMatch
        for _ in 0..<16 {
            let remaining = pickup.frame.maxY + 8 - footer.frame.minY
            if remaining <= 0 { break }
            let end = start.withOffset(.init(dx: 0, dy: -min(100, max(32, remaining + 10))))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.15)
        }
        XCTAssertLessThanOrEqual(pickup.frame.maxY, footer.frame.minY)
    }

    func testHomeCustodyAtMorningPickup() {
        let before = launch("card-shared-one", now: "2026-11-30T14:59:00Z")
        before.buttons["home-week-disclosure"].tap()
        let monday = custodyElements("home-custody-date-", before).allElementsBoundByIndex[1]
        XCTAssertTrue(monday.label.contains("Alexis"))
        XCTAssertEqual(labels("home-custody-group-", before), ["With Patrick, Everett"])
        XCTAssertEqual(labels("home-pickup-today-", before), ["Monday, November 30, 2026, 9:00 AM, To Alexis, For Everett"])
        before.terminate()
        let after = launch("card-shared-one", now: "2026-11-30T15:00:00Z")
        XCTAssertEqual(labels("home-custody-group-", after), ["With Alexis, Everett"])
        XCTAssertTrue(after.buttons["home-week-disclosure"].label.contains("No pickups in the next 24 hours"))
        after.buttons["home-week-disclosure"].tap()
        XCTAssertEqual(labels("home-pickup-later-", after), ["Wednesday, December 2, 2026, 9:00 AM, To Patrick, For Everett"])
    }

    func testPickupAgendaWithDateOnlyAndNoUpcomingPickup() throws {
        let now = "2026-11-30T22:16:00Z"
        let app = launch("card-date-only", now: now, appearance: "Light", size: .accessibilityLarge)
        app.buttons["home-week-disclosure"].tap()
        let pickups = custodyElements("home-pickup-", app)
        XCTAssertEqual(labels("home-pickup-", app), ["Tuesday, December 1, 2026, To Alexis, For Alexandra Rose & Christopher James"])
        XCTAssertTrue(app.staticTexts["Next pickup"].exists)
        let pickup = pickups.firstMatch
        let scroll = app.scrollViews["home-scroll"]
        for _ in 0..<5 where pickup.frame.maxY > app.tabBars.firstMatch.frame.minY { scroll.swipeUp() }
        XCTAssertTrue(pickup.isHittable)
        XCTAssertLessThanOrEqual(pickup.frame.maxY, app.tabBars.firstMatch.frame.minY)
        capture("pickup-date-only-long-names-large-text", app)
        pickup.tap()
        XCTAssertTrue(app.tabBars.buttons["Home"].isSelected)
        XCTAssertEqual(app.sheets.count, 0)
        app.terminate()

        let empty = launch("unscheduled", now: now)
        XCTAssertTrue(empty.buttons["home-week-disclosure"].label.contains("No pickups in the next 24 hours"))
        empty.buttons["home-week-disclosure"].tap()
        XCTAssertTrue(labels("home-pickup-", empty).isEmpty)
        XCTAssertFalse(empty.staticTexts["Next pickup"].exists)
        XCTAssertFalse(empty.staticTexts["Next pickups"].exists)
        let lastLegend = try XCTUnwrap(custodyElements("home-custody-legend-", empty).allElementsBoundByIndex.last)
        let card = empty.descendants(matching: .any)["home-custody-card"]
        XCTAssertLessThan(card.frame.maxY - lastLegend.frame.maxY, 34, "Expanded empty schedule ends after the legend.")
    }

    func testDeclineAndWithdrawRespectTheAccountAndReachHistory() {
        let family = UUID()
        var app = launch(family: family)
        let incoming = buttons("home-request-", app, label: "Night swap").firstMatch
        let declined = String(incoming.identifier.dropFirst("home-request-".count))
        tap(incoming, app)
        tap(app.buttons["schedule-request-decline"], app)
        returnToHome(app)
        XCTAssertFalse(app.buttons["home-request-" + declined].exists)
        let sent = buttons("home-request-", app, label: "Waiting").firstMatch
        let withdrawn = String(sent.identifier.dropFirst("home-request-".count))
        tap(sent, app)
        XCTAssertFalse(app.buttons["schedule-request-approve"].exists)
        tap(app.buttons["schedule-request-withdraw"], app)
        tap(app.alerts.buttons["Withdraw request"], app)
        returnToHome(app)
        XCTAssertEqual(buttons("home-request-", app).count, 0)
        app.terminate()
        app = launch(family: family, alexis: true)
        XCTAssertEqual(buttons("home-request-", app).count, 0)
        tap(app.buttons["home-view-all-requests"], app)
        XCTAssertTrue(app.buttons["schedule-requests-close"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier ENDSWITH %@", declined)).firstMatch.exists)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier ENDSWITH %@", withdrawn)).firstMatch.exists)
    }

    func testEventsActivityQuietAndWaitingStates() {
        let app = launch()
        XCTAssertEqual(buttons("home-event-", app).count, 2)
        for title in ["Thanksgiving Break", "Soccer practice"] {
            tap(buttons("home-event-", app, label: title).firstMatch, app)
            tap(app.buttons["calendar-event-close"], app)
        }
        let past = buttons("home-activity-", app, label: "Soccer practice").firstMatch
        tap(past, app)
        tap(app.buttons["calendar-event-close"], app)
        app.swipeUp()
        capture("03-events-and-activity", app)
        app.terminate()
        let quiet = launch("quiet")
        XCTAssertEqual(buttons("home-event-", quiet).count, 0)
        XCTAssertEqual(buttons("home-request-", quiet).count, 0)
        XCTAssertGreaterThan(buttons("home-activity-", quiet).count, 0)
        capture("04-quiet", quiet)
        quiet.terminate()
        let waiting = launch("waiting")
        XCTAssertEqual(buttons("home-request-", waiting).count, 1)
        XCTAssertTrue(buttons("home-request-", waiting, label: "Waiting").firstMatch.exists)
        capture("05-waiting", waiting)
        waiting.terminate()
        let unscheduled = launch("unscheduled")
        XCTAssertEqual(custodyElements("home-pickup-", unscheduled).count, 0)
    }

    func testEventCardsShowChildScopeOngoingEndAndLocalizedTime() {
        let scenario = "events-reference"
        let app = launch(scenario, now: "2026-12-01T16:30:00Z", appearance: "Dark")
        let cards = buttons("home-event-", app).allElementsBoundByIndex
        XCTAssertEqual(cards.count, 2)
        XCTAssertEqual(app.buttons["home-view-all-events"].label, "View all (2)")

        func spoken(_ card: XCUIElement) -> String {
            card.label.components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }.joined(separator: " ")
        }
        XCTAssertEqual(spoken(cards[0]), "New event, For Everett & Elijah, Ongoing, Ends Dec 3")
        XCTAssertEqual(spoken(cards[1]), "Test, For Everett, Tue, Dec 1, 3 PM CST")
        XCTAssertEqual(cards[0].frame.height, 58, accuracy: 4)
        XCTAssertEqual(cards[1].frame.minY - cards[0].frame.maxY, 12, accuracy: 0.5)
        XCTAssertFalse(buttons("home-event-", app, label: "Morning checkup").firstMatch.exists)
        capture("Events - winter reference", app)
        for (card, title) in zip(cards, ["New event", "Test"]) {
            tap(card, app)
            XCTAssertEqual(app.textFields["Event title"].value as? String, title)
            tap(app.buttons["calendar-event-close"], app)
        }
        app.terminate()

        let after = launch(scenario, now: "2026-12-01T22:01:00Z")
        XCTAssertEqual(after.buttons["home-view-all-events"].label, "View all (1)")
        XCTAssertFalse(buttons("home-event-", after, label: "Test,").firstMatch.exists)
        XCTAssertTrue(buttons("home-event-", after, label: "New event").firstMatch.exists)
        after.terminate()

        let summer = launch(scenario, now: "2027-06-15T15:30:00Z", appearance: "Light")
        let practice = buttons("home-event-", summer, label: "Summer practice").firstMatch
        XCTAssertEqual(spoken(practice), "Summer practice, For Everett, Tue, Jun 15, 3:30 PM CDT")
    }

    func testEventsPreviewOpensAllEligibleOccurrencesAndRefreshesAfterAnEdit() {
        let app = launch("coming-up-week", now: "2026-11-29T15:00:00Z")
        let events = buttons("home-event-", app)
        let titles = ["Thanksgiving Break", "Soccer practice", "Book fair"]
        XCTAssertEqual(events.count, titles.count)
        for (row, title) in zip(events.allElementsBoundByIndex, titles) {
            XCTAssertTrue(row.label.hasPrefix(title), row.label)
        }
        checkEventsLayout(app, lastItem: events.element(boundBy: 2))
        XCTAssertFalse(app.staticTexts["No events in the next 7 days."].exists)
        let viewAll = app.buttons["home-view-all-events"]
        XCTAssertEqual(viewAll.label, "View all (4)")
        tap(buttons("home-event-", app, label: "Soccer practice").firstMatch, app)
        XCTAssertEqual(app.textFields["Event title"].value as? String, "Soccer practice")
        tap(app.buttons["calendar-event-close"], app)
        capture("Events - four eligible occurrences", app)

        tap(viewAll, app)
        XCTAssertTrue(app.navigationBars["Events"].waitForExistence(timeout: 5))
        let listed = buttons("home-list-event-", app).allElementsBoundByIndex
        XCTAssertEqual(listed.count, 4)
        for (row, title) in zip(listed, titles + ["Winter concert"]) {
            XCTAssertTrue(row.label.hasPrefix(title), row.label)
        }
        tap(listed[3], app)
        XCTAssertEqual(app.textFields["Event title"].value as? String, "Winter concert")
        tap(app.buttons["calendar-event-back"], app)
        XCTAssertTrue(listed[3].exists)
        tap(listed[0], app)
        XCTAssertEqual(app.textFields["Event title"].value as? String, "Thanksgiving Break")
        tap(app.buttons["calendar-event-close"], app)
        tap(buttons("home-event-", app, label: "Book fair").firstMatch, app)
        tap(app.buttons["event-dates"], app)
        tap(app.buttons["event-range-start"], app)
        tap(app.buttons["event-range-day-2026-12-06"], app)
        tap(app.buttons["event-range-done"], app)
        tap(app.buttons["calendar-event-save"], app)
        XCTAssertTrue(buttons("home-event-", app, label: "Winter concert").firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(events.count, 3)
        XCTAssertEqual(viewAll.label, "View all (3)")
    }

    func testEventsQuietWeekWithFutureEvents() {
        let app = launch("coming-up-week", now: "2026-11-18T15:00:00Z")
        let empty = app.staticTexts["No events in the next 7 days."]
        XCTAssertTrue(empty.exists)
        checkEventsLayout(app, lastItem: empty)
        XCTAssertEqual(empty.frame.minX, app.staticTexts["Events"].frame.minX, accuracy: 1)
        XCTAssertEqual(buttons("home-event-", app).count, 0)
        let viewAll = app.buttons["home-view-all-events"]
        XCTAssertEqual(viewAll.label, "View all (0)")
        tap(viewAll, app)
        XCTAssertTrue(app.navigationBars["Events"].waitForExistence(timeout: 5))
        XCTAssertEqual(buttons("home-list-event-", app).count, 0)
        tap(app.buttons["home-events-close"], app)
        capture("Events - quiet week", app)

        app.tabBars.buttons["Calendar"].tap()
        tap(app.buttons["calendar-mode-month"], app)
        tap(app.buttons["calendar-day-2026-11-25"], app)
        XCTAssertTrue(buttons("calendar-day-event-", app, label: "Thanksgiving Break").firstMatch.waitForExistence(timeout: 5))
    }

    func testEventsRefreshWhileHomeIsOpenAtFamilyMidnight() {
        let app = launch("coming-up-week", now: "2026-11-19T05:59:48Z")
        let empty = app.staticTexts["No events in the next 7 days."]
        XCTAssertTrue(empty.exists)
        let closure = buttons("home-event-", app, label: "Thanksgiving Break").firstMatch
        // The fixture clock advances from an offset, while TimelineView ticks on real minute boundaries.
        XCTAssertTrue(closure.waitForExistence(timeout: 75))
        XCTAssertEqual(buttons("home-event-", app).count, 1)
        XCTAssertFalse(empty.exists)
        XCTAssertEqual(app.buttons["home-view-all-events"].label, "View all (1)")
        checkEventsLayout(app, lastItem: closure)
        capture("Events - one eligible occurrence", app)
        XCTAssertTrue(app.tabBars.buttons["Home"].isSelected)
    }

    func testCompactQuietHomeAndActivityHistory() {
        let app = launch("compact-quiet", now: "2026-11-29T19:00:00Z", appearance: "Dark")
        let current = labels("home-custody-group-", app)
        XCTAssertEqual(current.count, 1)
        XCTAssertTrue(current[0].contains("With Patrick") && current[0].contains("Everett & Elijah"), current[0])
        XCTAssertFalse(app.staticTexts["No upcoming handoff"].exists)
        let sent = buttons("home-request-", app).firstMatch
        XCTAssertEqual(sent.label, "Night swap, For Everett & Elijah, Waiting for Alexis, Patrick asks for, Nov 30–Dec 1, 2 nights, Alexis gets in return, Dec 2–3, 2 nights")
        XCTAssertEqual(buttons("home-request-", app).count, 1)
        XCTAssertTrue(app.staticTexts["No events in the next 7 days."].exists)
        XCTAssertEqual(app.staticTexts.matching(identifier: "Events").count, 1)
        XCTAssertEqual(buttons("home-event-", app).count, 0)
        let activities = buttons("home-activity-", app).allElementsBoundByIndex
        XCTAssertEqual(activities.count, 2)
        XCTAssertTrue(activities[0].label.localizedCaseInsensitiveContains("withdrawn"), activities[0].label)
        XCTAssertTrue(activities[1].label.contains("Patrick added Karate Practice"), activities[1].label)
        capture("Compact Home - quiet", app)

        tap(sent, app)
        XCTAssertTrue(app.buttons["schedule-request-withdraw"].waitForExistence(timeout: 5))
        tap(app.buttons["schedule-request-close"], app)
        tap(app.buttons["home-view-all-requests"], app)
        XCTAssertTrue(app.staticTexts["Pending"].waitForExistence(timeout: 5))
        tap(app.buttons["schedule-requests-close"], app)
        tap(activities[0], app)
        tap(app.buttons["schedule-request-close"], app)
        tap(activities[1], app)
        XCTAssertEqual(app.textFields["Event title"].value as? String, "Karate Practice")
        tap(app.buttons["calendar-event-close"], app)

        tap(app.buttons["home-view-all-activity"], app)
        let library = buttons("home-activity-", app, label: "Library visit").firstMatch
        tap(library, app)
        XCTAssertEqual(app.textFields["Event title"].value as? String, "Library visit")
        tap(app.buttons["calendar-event-back"], app)
        XCTAssertTrue(library.waitForExistence(timeout: 5))
        tap(app.buttons["home-activity-history-close"], app)
        XCTAssertEqual(buttons("home-activity-", app).count, 2)
    }

    func testCompactBusyHomeAndDestinations() {
        let app = launch("compact-busy", now: "2026-11-29T15:00:00Z", appearance: "Light")
        let groups = labels("home-custody-group-", app)
        XCTAssertEqual(groups.count, 2)
        XCTAssertTrue(groups.contains { $0.contains("Patrick") && $0.contains("Everett") })
        XCTAssertTrue(groups.contains { $0.contains("Alexis") && $0.contains("Elijah") })
        app.buttons["home-week-disclosure"].tap()
        XCTAssertTrue(labels("home-pickup-", app).contains { $0.hasSuffix("To Alexis, For Everett") })
        app.buttons["home-week-disclosure"].tap()
        let review = buttons("home-request-", app, label: "Night swap").firstMatch
        XCTAssertEqual(review.value as? String, "Unread")
        XCTAssertTrue(review.label.contains("Everett"), review.label)
        XCTAssertFalse(review.label.contains("Both children"), review.label)
        let events = buttons("home-event-", app).allElementsBoundByIndex
        XCTAssertEqual(events.count, 3)
        for (event, title) in zip(events, ["Thanksgiving Break", "Soccer practice", "Book fair"]) {
            XCTAssertTrue(event.label.hasPrefix(title), event.label)
        }
        capture("Compact Home - busy", app)
        tap(review, app)
        XCTAssertTrue(app.buttons["schedule-request-approve"].waitForExistence(timeout: 5))
        tap(app.buttons["schedule-request-close"], app)
        XCTAssertNotEqual(review.value as? String, "Unread")
        tap(events[0], app)
        XCTAssertEqual(app.textFields["Event title"].value as? String, "Thanksgiving Break")
        tap(app.buttons["calendar-event-close"], app)
        tap(app.buttons["home-view-all-events"], app)
        XCTAssertTrue(app.navigationBars["Events"].waitForExistence(timeout: 5))
        XCTAssertTrue(buttons("home-list-event-", app, label: "Winter concert").firstMatch.exists)
        tap(app.buttons["home-events-close"], app)
        checkActivityAboveTabBar(app)
    }

    func testCompactHomeActivityAboveTabBarAtAccessibilitySize() {
        let app = launch("compact-busy", now: "2026-11-29T15:00:00Z", appearance: "Dark",
                         size: .accessibilityExtraExtraExtraLarge)
        checkActivityAboveTabBar(app)
    }

    private func checkActivityAboveTabBar(_ app: XCUIApplication) {
        let last = buttons("home-activity-", app).allElementsBoundByIndex.last
        guard let last else { return XCTFail("Home needs recent activity for this check.") }
        let tabBar = app.tabBars.firstMatch
        let scroll = app.scrollViews["home-scroll"]
        for _ in 0..<12 where !last.isHittable || last.frame.maxY > tabBar.frame.minY {
            scroll.swipeUp()
        }
        XCTAssertTrue(last.isHittable)
        let clearance = tabBar.frame.minY - last.frame.maxY
        XCTAssertGreaterThanOrEqual(clearance, 0, "Final activity row extends underneath the tab bar.")
        let measurement = XCTAttachment(string: "Final Home activity row clears the tab bar by \(clearance) pt.")
        measurement.name = "Last activity row clearance"
        measurement.lifetime = .keepAlways
        add(measurement)
        tap(last, app)
        XCTAssertTrue(app.buttons["calendar-event-close"].waitForExistence(timeout: 5))
    }

    func testSettingsReturnToEachTabAndCalendarKeepsItsControls() {
        let app = launch()
        let tabs = app.tabBars.firstMatch.buttons
        XCTAssertEqual(tabs.allElementsBoundByIndex.map(\.label), ["Home", "Calendar", "Meals", "School", "Stories"])
        for title in ["Home", "Meals", "School", "Stories"] {
            tabs[title].tap()
            tap(app.buttons["open-settings"], app)
            XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
            app.navigationBars["Settings"].buttons.element(boundBy: 0).tap()
            XCTAssertTrue(app.buttons["open-settings"].waitForExistence(timeout: 5))
            XCTAssertTrue(tabs[title].isSelected)
        }
        tabs["Calendar"].tap()
        for mode in ["month", "week"] {
            tap(app.buttons["calendar-mode-" + mode], app)
            XCTAssertTrue(app.buttons["calendar-child-picker"].exists)
            XCTAssertFalse(app.buttons["open-settings"].exists)
            capture(mode == "month" ? "06-calendar-month" : "07-calendar-week", app)
            tap(app.buttons["Calendar options"], app)
            tap(app.buttons[mode == "month" ? "Custody" : "Other"], app)
            tap(app.buttons["Add event"], app)
            XCTAssertTrue(app.navigationBars["New event"].waitForExistence(timeout: 5))
            tap(app.buttons["Cancel"], app)
        }
    }
}

extension HomeFlowTests {
    private struct CardReference {
        let name: String
        let now: String
        let groups: [String]
        let preview: [String]
        let later: [String]
        let strips: [String]
    }

    private var cardReferences: [CardReference] {
        let dayNumbers = ["Tuesday": 1, "Wednesday": 2, "Thursday": 3, "Friday": 4, "Saturday": 5]
        func pickup(_ weekday: String, to: String, children: String, time: String = "9:00 AM") -> String {
            "\(weekday), December \(dayNumbers[weekday]!), 2026, \(time), To \(to), For \(children)"
        }
        return [
            .init(name: "01-one-quiet", now: "2026-12-01T14:00:00Z",
                  groups: ["With Alexis, Everett"],
                  preview: [],
                  later: [pickup("Wednesday", to: "Patrick", children: "Everett")], strips: ["PAAPPPA"]),
            .init(name: "02-one-pickup", now: "2026-12-02T14:00:00Z",
                  groups: ["With Alexis, Everett"],
                  preview: [pickup("Wednesday", to: "Patrick", children: "Everett")],
                  later: [pickup("Saturday", to: "Alexis", children: "Everett")], strips: ["PAAPPPA"]),
            .init(name: "03-two-shared-quiet", now: "2026-12-01T14:00:00Z",
                  groups: ["With Alexis, Everett & Elijah"],
                  preview: [],
                  later: [pickup("Wednesday", to: "Patrick", children: "Everett & Elijah")], strips: ["PAAPPPA"]),
            .init(name: "04-two-shared-pickup", now: "2026-12-02T14:00:00Z",
                  groups: ["With Alexis, Everett & Elijah"],
                  preview: [pickup("Wednesday", to: "Patrick", children: "Everett & Elijah")],
                  later: [pickup("Saturday", to: "Alexis", children: "Everett & Elijah")], strips: ["PAAPPPA"]),
            .init(name: "05-two-split-quiet", now: "2026-12-01T01:16:00Z",
                  groups: ["With Alexis, Everett", "With Patrick, Elijah"],
                  preview: [pickup("Tuesday", to: "Alexis", children: "Elijah")],
                  later: [pickup("Wednesday", to: "Patrick", children: "Everett")], strips: ["AAAPPPA", "PPAAPPP"]),
            .init(name: "06-two-split-pickup", now: "2026-12-01T14:00:00Z",
                  groups: ["With Alexis, Everett", "With Patrick, Elijah"],
                  preview: [pickup("Tuesday", to: "Alexis", children: "Elijah")],
                  later: [pickup("Wednesday", to: "Patrick", children: "Everett"),
                          pickup("Thursday", to: "Patrick", children: "Elijah")], strips: ["PAAPPPA", "PPAAPPP"]),
            .init(name: "07-two-simultaneous", now: "2026-12-02T14:00:00Z",
                  groups: ["With Alexis, Everett", "With Patrick, Elijah"],
                  preview: [pickup("Wednesday", to: "Alexis", children: "Elijah"), pickup("Wednesday", to: "Patrick", children: "Everett")],
                  later: [pickup("Thursday", to: "Patrick", children: "Elijah"),
                          pickup("Saturday", to: "Alexis", children: "Everett")], strips: ["PAAPPPA", "PPPAPPP"]),
            .init(name: "08-three-shared-quiet", now: "2026-12-01T14:00:00Z",
                  groups: ["With Alexis, Everett, Elijah & Avery"],
                  preview: [],
                  later: [pickup("Wednesday", to: "Patrick", children: "Everett, Elijah & Avery")], strips: ["PAAPPPA"]),
            .init(name: "09-three-shared-pickup", now: "2026-12-02T14:00:00Z",
                  groups: ["With Alexis, Everett, Elijah & Avery"],
                  preview: [pickup("Wednesday", to: "Patrick", children: "Everett, Elijah & Avery")],
                  later: [pickup("Saturday", to: "Alexis", children: "Everett, Elijah & Avery")], strips: ["PAAPPPA"]),
            .init(name: "10-three-split-quiet", now: "2026-12-01T01:16:00Z",
                  groups: ["With Alexis, Everett & Avery", "With Patrick, Elijah"],
                  preview: [pickup("Tuesday", to: "Alexis", children: "Elijah")],
                  later: [pickup("Wednesday", to: "Patrick", children: "Everett & Avery")], strips: ["AAAPPPA", "PPAAPPP", "AAAPPAA"]),
            .init(name: "11-three-mixed-pickups", now: "2026-12-02T14:00:00Z",
                  groups: ["With Alexis, Everett & Avery", "With Patrick, Elijah"],
                  preview: [pickup("Wednesday", to: "Patrick", children: "Everett & Avery"), pickup("Wednesday", to: "Alexis", children: "Elijah", time: "3:30 PM")],
                  later: [pickup("Thursday", to: "Patrick", children: "Elijah"),
                          pickup("Friday", to: "Alexis", children: "Avery"),
                          pickup("Saturday", to: "Alexis", children: "Everett")], strips: ["PAAPPPA", "PPPAPPP", "PAAPPAA"]),
            .init(name: "12-after-final-pickup", now: "2026-12-01T15:30:00Z",
                  groups: ["With Alexis, Everett, Elijah & Avery"],
                  preview: [pickup("Wednesday", to: "Patrick", children: "Everett & Avery")],
                  later: [pickup("Thursday", to: "Patrick", children: "Elijah")], strips: ["PAAPPPA", "PPAAPPP", "PAAPPAA"]),
            .init(name: "13-between-pickups", now: "2026-12-02T18:00:00Z",
                  groups: ["With Patrick, Everett, Elijah & Avery"],
                  preview: [pickup("Wednesday", to: "Alexis", children: "Elijah", time: "3:30 PM"),
                            pickup("Thursday", to: "Patrick", children: "Elijah")],
                  later: [pickup("Friday", to: "Alexis", children: "Avery"),
                          pickup("Saturday", to: "Alexis", children: "Everett")], strips: ["PAAPPPA", "PPPAPPP", "PAAPPAA"]),
            .init(name: "14-three-individual-pickups", now: "2026-12-02T14:00:00Z",
                  groups: ["With Alexis, Everett & Avery", "With Patrick, Elijah"],
                  preview: [pickup("Wednesday", to: "Patrick", children: "Everett"), pickup("Wednesday", to: "Patrick", children: "Avery", time: "11:00 AM"), pickup("Wednesday", to: "Alexis", children: "Elijah", time: "3:30 PM")],
                  later: [pickup("Thursday", to: "Patrick", children: "Elijah"),
                          pickup("Friday", to: "Alexis", children: "Avery"),
                          pickup("Saturday", to: "Alexis", children: "Everett")], strips: ["PAAPPPA", "PPPAPPP", "PAAPPAA"]),
        ]
    }

    func testCustodyCardReferenceDark() throws { try checkCardReferences(appearance: "Dark") }
    func testCustodyCardReferenceLight() throws { try checkCardReferences(appearance: "Light") }

    private func checkCardReferences(appearance: String) throws {
        for reference in cardReferences {
            let app = launch("card-reference-" + reference.name, now: reference.now, appearance: appearance)
            let toggle = app.buttons["home-week-disclosure"]
            XCTAssertTrue(toggle.waitForExistence(timeout: 5))
            XCTAssertEqual(toggle.value as? String, "Collapsed")
            let week = app.descendants(matching: .any)["home-custody-week-title"]
            XCTAssertFalse(week.exists)
            XCTAssertEqual(labels("home-custody-group-", app), reference.groups)
            XCTAssertEqual(labels("home-pickup-today-", app), reference.preview)
            XCTAssertTrue(labels("home-pickup-later-", app).isEmpty)
            let expectedToggle = reference.preview.isEmpty ? "No pickups in the next 24 hours, Show week" : "Show week"
            XCTAssertEqual(toggle.label, expectedToggle)
            let heading = app.staticTexts["home-today-pickup-heading"]
            if reference.preview.isEmpty {
                XCTAssertFalse(heading.exists)
            } else {
                XCTAssertEqual(heading.label, reference.preview.count == 1 ? "Next pickup" : "Next pickups")
            }
            XCTAssertGreaterThanOrEqual(toggle.frame.height, 44 - 0.001)
            let fixedPosition = toggle.coordinate(withNormalizedOffset: .init(dx: 0.9, dy: 0.5))
            let compactFrame = toggle.frame
            let summaryFrames = custodyElements("home-custody-group-", app).allElementsBoundByIndex.map(\.frame)
            let pickupFrames = custodyElements("home-pickup-today-", app).allElementsBoundByIndex.map(\.frame)
            let name = reference.name + "--" + appearance.lowercased()
            capture(name + "-compact", app)
            fixedPosition.tap()
            XCTAssertTrue(week.waitForExistence(timeout: 5))
            XCTAssertEqual(toggle.value as? String, "Expanded")
            XCTAssertEqual(toggle.label, expectedToggle.replacingOccurrences(of: "Show week", with: "Hide week"))
            XCTAssertEqual(toggle.frame.midY, compactFrame.midY, accuracy: 1)
            XCTAssertEqual(toggle.frame.minX, compactFrame.minX, accuracy: 1)
            let expandedSummaries = custodyElements("home-custody-group-", app).allElementsBoundByIndex.map(\.frame)
            let expandedPickups = custodyElements("home-pickup-today-", app).allElementsBoundByIndex.map(\.frame)
            for (expanded, compact) in zip(expandedSummaries + expandedPickups, summaryFrames + pickupFrames) {
                XCTAssertEqual(expanded.minX, compact.minX, accuracy: 0.34)
                XCTAssertEqual(expanded.minY, compact.minY, accuracy: 0.34)
            }
            XCTAssertEqual(labels("home-pickup-later-", app), reference.later)
            XCTAssertEqual(labels("home-custody-legend-", app), ["Patrick", "Alexis"])
            let cellLabels = labels("home-custody-date-", app)
            XCTAssertEqual(cellLabels.count, reference.strips.count * 7)
            XCTAssertEqual(cellLabels.filter { $0.contains("Today") }.count, reference.strips.count)
            let expectedOwners = reference.strips.flatMap { $0.map { $0 == "P" ? "Patrick" : "Alexis" } }
            for (label, owner) in zip(cellLabels, expectedOwners) { XCTAssertTrue(label.contains(owner), label) }
            XCTAssertEqual(app.staticTexts["home-later-pickup-heading"].label, reference.later.count == 1 ? "Next pickup" : "Next pickups")
            capture(name + "-expanded", app)
            fixedPosition.tap()
            XCTAssertEqual(toggle.value as? String, "Collapsed")
            XCTAssertFalse(week.exists)
            XCTAssertEqual(toggle.frame.midY, compactFrame.midY, accuracy: 1)
            fixedPosition.tap()
            let last = try XCTUnwrap(custodyElements("home-pickup-later-", app).allElementsBoundByIndex.last)
            if last.frame.maxY > app.tabBars.firstMatch.frame.minY {
                revealPickup(last, in: app)
                XCTAssertTrue(last.isHittable)
                capture(name + "-expanded-lower", app)
            }
            app.terminate()
        }
    }

    func testCustodyCardAtNarrowWidth() {
        let app = launch("card-reference-14-three-individual-pickups", now: "2026-12-02T14:00:00Z", appearance: "Dark")
        let toggle = app.buttons["home-week-disclosure"]
        let pickups = custodyElements("home-pickup-today-", app).allElementsBoundByIndex
        XCTAssertEqual(pickups.count, 3)
        let bounds = app.frame
        for row in pickups {
            XCTAssertGreaterThanOrEqual(row.frame.minX, bounds.minX + 16)
            XCTAssertLessThanOrEqual(row.frame.maxX, bounds.maxX - 16)
        }
        if toggle.frame.maxY > app.tabBars.firstMatch.frame.minY { revealPickup(toggle, in: app) }
        XCTAssertTrue(toggle.isHittable)
        capture("narrow-pickups-compact", app)
        toggle.tap()
        XCTAssertEqual(labels("home-custody-date-", app).count, 21)
        capture("narrow-pickups-expanded", app)
        if let last = custodyElements("home-pickup-later-", app).allElementsBoundByIndex.last {
            revealPickup(last, in: app)
            capture("narrow-pickups-expanded-lower", app)
        }
    }

    func testExpandedCustodyUpdatesAtTransferAndForeground() {
        let app = launch("card-reference-06-two-split-pickup", now: "2026-12-01T14:59:44Z", appearance: "Dark")
        let toggle = app.buttons["home-week-disclosure"]
        XCTAssertTrue(labels("home-custody-group-", app).contains("With Patrick, Elijah"))
        toggle.tap()
        let updated = custodyElements("home-custody-group-", app).matching(NSPredicate(format: "label == %@", "With Alexis, Everett & Elijah")).firstMatch
        XCTAssertTrue(updated.waitForExistence(timeout: 45))
        XCTAssertEqual(labels("home-pickup-today-", app), ["Wednesday, December 2, 2026, 9:00 AM, To Patrick, For Everett"])
        XCTAssertEqual(toggle.label, "Hide week")
        XCTAssertEqual(toggle.value as? String, "Expanded")
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertEqual(toggle.value as? String, "Expanded")
        XCTAssertTrue(updated.exists)
    }

    func testHomeShowsEverettsWednesdayPickupWithin24HoursAndElijahsThursdayPickupInWeek() {
        let app = launch("card-reference-06-two-split-pickup", now: "2026-12-01T19:56:00Z", appearance: "Dark")
        let toggle = app.buttons["home-week-disclosure"]
        let everett = "Wednesday, December 2, 2026, 9:00 AM, To Patrick, For Everett"
        let elijah = "Thursday, December 3, 2026, 9:00 AM, To Patrick, For Elijah"
        XCTAssertEqual(labels("home-custody-group-", app), ["With Alexis, Everett & Elijah"])
        XCTAssertEqual(app.staticTexts["home-today-pickup-heading"].label, "Next pickup")
        XCTAssertEqual(labels("home-pickup-", app), [everett])
        capture("Home-24-hour-pickup-December-1", app)
        tap(toggle, app)
        XCTAssertEqual(labels("home-pickup-today-", app), [everett])
        XCTAssertEqual(labels("home-pickup-later-", app), [elijah])
        XCTAssertEqual(toggle.value as? String, "Expanded")
        tap(toggle, app)
        XCTAssertEqual(labels("home-pickup-", app), [everett])
        XCTAssertEqual(toggle.value as? String, "Collapsed")
    }

    func testTomorrowPickupEntersPreviewWhileHomeStaysOpen() {
        // Tuesday has no transfer for Everett. The only change at 9 AM Tuesday
        // is Wednesday's 9 AM pickup entering the 24-hour window.
        let app = launch("card-reference-01-one-quiet", now: "2026-12-01T14:59:46Z", appearance: "Dark")
        let toggle = app.buttons["home-week-disclosure"]
        XCTAssertEqual(toggle.label, "No pickups in the next 24 hours, Show week")
        XCTAssertTrue(labels("home-pickup-", app).isEmpty)
        tap(toggle, app)
        let everett = "Wednesday, December 2, 2026, 9:00 AM, To Patrick, For Everett"
        XCTAssertEqual(labels("home-pickup-later-", app), [everett])
        XCTAssertTrue(custodyElements("home-pickup-today-", app).firstMatch.waitForExistence(timeout: 30))
        XCTAssertEqual(labels("home-pickup-today-", app), [everett])
        XCTAssertTrue(labels("home-pickup-later-", app).isEmpty)
        XCTAssertEqual(toggle.value as? String, "Expanded")
    }

    func testHomeReplacesThePreviewPickupAfterAnAcceptedScheduleChange() {
        let app = launch("card-reference-06-two-split-pickup", alexis: true, now: "2026-12-05T19:56:00Z")
        let sunday = "Sunday, December 6, 2026, 9:00 AM, "
        XCTAssertEqual(labels("home-pickup-today-", app), [sunday + "To Patrick, For Everett"])
        tap(buttons("home-request-", app).firstMatch, app)
        tap(app.buttons["schedule-request-approve"], app)
        XCTAssertTrue(app.staticTexts["swap-accepted-confirmation"].waitForExistence(timeout: 8))
        returnToHome(app)
        XCTAssertEqual(labels("home-pickup-today-", app), [sunday + "To Alexis, For Elijah"])
    }

    func testExpandedCustodyUpdatesAtFamilyMidnight() {
        let app = launch("card-reference-06-two-split-pickup", now: "2026-12-01T05:59:45Z", appearance: "Dark")
        let toggle = app.buttons["home-week-disclosure"]
        let tuesdayPickup = "Tuesday, December 1, 2026, 9:00 AM, To Alexis, For Elijah"
        XCTAssertEqual(labels("home-pickup-today-", app), [tuesdayPickup])
        toggle.tap()
        let tuesday = app.staticTexts.matching(identifier: "home-date")
            .matching(NSPredicate(format: "label CONTAINS %@", "Tuesday")).firstMatch
        XCTAssertTrue(tuesday.waitForExistence(timeout: 35))
        XCTAssertEqual(labels("home-pickup-today-", app), [tuesdayPickup])
        XCTAssertEqual(toggle.value as? String, "Expanded")
        XCTAssertEqual(labels("home-pickup-later-", app).count, 2)
    }

    func testExpandedCustodyUpdatesWhenReturningAfterPickup() async throws {
        let app = launch("card-reference-06-two-split-pickup", now: "2026-12-01T14:59:44Z", appearance: "Dark")
        let toggle = app.buttons["home-week-disclosure"]
        XCTAssertTrue(labels("home-custody-group-", app).contains("With Patrick, Elijah"))
        toggle.tap()
        XCUIDevice.shared.press(.home)
        // Cross the confirmed transfer with Home backgrounded. Foregrounding must catch up immediately.
        try await Task.sleep(for: .seconds(16))
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
        let reunited = custodyElements("home-custody-group-", app)
            .matching(NSPredicate(format: "label == %@", "With Alexis, Everett & Elijah")).firstMatch
        XCTAssertTrue(reunited.waitForExistence(timeout: 2))
        XCTAssertEqual(labels("home-custody-group-", app), ["With Alexis, Everett & Elijah"])
        XCTAssertEqual(labels("home-pickup-today-", app), ["Wednesday, December 2, 2026, 9:00 AM, To Patrick, For Everett"])
        XCTAssertEqual(toggle.label, "Hide week")
        XCTAssertEqual(toggle.value as? String, "Expanded")
    }
}


extension HomeFlowTests {
    private struct NightSwapReference {
        let name: String
        let rows: [Row]

        struct Row {
            let children: String
            let requester: String
            let requestDates: String
            let requestCount: String
            let returnDates: String
            let returnCount: String
            var year: String?
            var reviewer: String { requester == "Patrick" ? "Alexis" : "Patrick" }

            init(_ children: String, _ requester: String, _ requested: String, _ count: String,
                 _ returned: String, _ returnCount: String, year: String? = nil) {
                self.children = children
                self.requester = requester
                requestDates = requested
                requestCount = count
                returnDates = returned
                self.returnCount = returnCount
                self.year = year
            }

            var spokenParts: [String] {
                ["Night swap, For " + children, "Waiting for " + reviewer, year,
                 requester + " asks for", requestDates, requestCount,
                 reviewer + " gets in return", returnDates, returnCount].compactMap { $0 }
            }
        }
    }

    private var swapReferences: [NightSwapReference] {
        [
            .init(name: "01-two-pending-swaps", rows: [
                .init("Everett & Elijah", "Patrick", "Dec 9–11", "3 nights", "Dec 2–4", "3 nights"),
                .init("Everett & Elijah", "Patrick", "Feb 6–7, 13–15", "5 nights", "Jan 29–Feb 2", "5 nights", year: "Jan–Feb 2027")
            ]),
            .init(name: "02-single-night-swap", rows: [.init("Everett", "Patrick", "Dec 15", "1 night", "Dec 17", "1 night")]),
            .init(name: "03-alexis-requests", rows: [.init("Elijah", "Alexis", "Dec 16–18", "3 nights", "Dec 23–25", "3 nights")]),
            .init(name: "04-unequal-nights", rows: [.init("Everett & Elijah", "Patrick", "Dec 21–22", "2 nights", "Dec 23–25", "3 nights")]),
            .init(name: "05-split-dates", rows: [.init("Elijah", "Patrick", "Dec 5, 14–15, 19", "4 nights", "Dec 7–8, 17–18", "4 nights")]),
            .init(name: "06-across-new-years", rows: [
                .init("Everett & Elijah", "Alexis", "Dec 31, 2026–Jan 2, 2027", "3 nights", "Jan 8–10, 2027", "3 nights")
            ]),
            .init(name: "07-three-children", rows: [
                .init("Everett, Elijah & Avery", "Patrick", "Mar 19–21", "3 nights", "Mar 26–28", "3 nights", year: "Mar 2027")
            ]),
            .init(name: "08-different-recipients", rows: [
                .init("Everett", "Patrick", "Dec 1", "1 night", "Dec 3", "1 night"),
                .init("Elijah", "Alexis", "Dec 7–8", "2 nights", "Dec 14–15", "2 nights")
            ])
        ]
    }

    func testHomeNightSwapReferenceDark() throws { try checkNightSwapReferences(appearance: "Dark") }
    func testHomeNightSwapReferenceLight() throws { try checkNightSwapReferences(appearance: "Light") }

    func testHomeNightSwapAccessibility() throws {
        try checkNightSwapReferences(appearance: "Dark", size: .accessibilityLarge)
    }

    private func checkNightSwapReferences(appearance: String, size: UIContentSizeCategory = .large) throws {
        let accessible = size != .large
        let cases = accessible ? swapReferences.filter { $0.name.hasPrefix("05-") || $0.name.hasPrefix("06-") } : swapReferences
        for reference in cases {
            // The existing Home ordering puts the signed-in parent's incoming requests first.
            let app = launch("night-swap-" + reference.name, alexis: reference.name.hasPrefix("08-"),
                             now: "2026-11-30T15:00:00Z", appearance: appearance, size: size)
            let previews = buttons("home-request-", app).allElementsBoundByIndex
            XCTAssertEqual(previews.count, reference.rows.count, reference.name)
            for reviewer in ["Alexis", "Patrick"] {
                let waiting = app.staticTexts.matching(NSPredicate(format: "label == %@", "Waiting for " + reviewer))
                XCTAssertEqual(waiting.count, reference.rows.contains { $0.reviewer == reviewer } ? 1 : 0, reference.name)
            }
            for (preview, row) in zip(previews, reference.rows) {
                let description = preview.label.replacingOccurrences(of: "\u{00a0}", with: " ")
                    .replacingOccurrences(of: "\u{202f}", with: " ").replacingOccurrences(of: "\u{2060}", with: "")
                XCTAssertEqual(description, row.spokenParts.joined(separator: ", "), reference.name)
                XCTAssertGreaterThanOrEqual(preview.frame.height, 44)
                XCTAssertGreaterThanOrEqual(preview.frame.minX, 0)
                XCTAssertLessThanOrEqual(preview.frame.maxX, app.frame.width + 0.01)
            }
            let last = try XCTUnwrap(previews.last)
            if last.frame.maxY > app.tabBars.firstMatch.frame.minY - 4 { revealPickup(last, in: app) }
            let suffix = "\(Int(app.frame.width.rounded()))pt-" + appearance.lowercased() + (accessible ? "-large-type" : "")
            capture("night-swap-" + reference.name + "--" + suffix, app)
            app.terminate()
        }
    }

    func testHomeNightSwapDetailsForBothParentsAndViewAll() throws {
        let family = UUID()
        let reference = swapReferences[0]
        var senderIDs = [String]()
        var senderLabels = [String]()
        for reviewing in [false, true] {
            let app = launch("night-swap-" + reference.name, family: family, alexis: reviewing,
                             now: "2026-11-30T15:00:00Z", appearance: "Dark")
            let rows = buttons("home-request-", app).allElementsBoundByIndex
            XCTAssertEqual(app.buttons["home-view-all-requests"].label, "View all (2)")
            let ids = rows.map { String($0.identifier.dropFirst("home-request-".count)) }
            XCTAssertEqual(ids.count, 2)
            XCTAssertNotEqual(ids[0], ids[1])
            if reviewing {
                XCTAssertEqual(ids, senderIDs)
                XCTAssertEqual(rows.map(\.label), senderLabels)
            } else {
                senderIDs = ids
                senderLabels = rows.map(\.label)
            }
            for (index, row) in rows.enumerated() {
                tap(row, app)
                XCTAssertTrue(app.navigationBars["Swap request"].waitForExistence(timeout: 5))
                let expected = reference.rows[index]
                XCTAssertEqual(app.staticTexts["swap-review-transfer-return"].label, expected.requester + " gets")
                XCTAssertEqual(app.staticTexts["swap-review-transfer-cover"].label, expected.reviewer + " gets")
                XCTAssertEqual(app.staticTexts["swap-review-count-return"].label, expected.requestCount)
                XCTAssertEqual(app.staticTexts["swap-review-count-cover"].label, expected.returnCount)
                XCTAssertEqual(app.staticTexts["schedule-request-children"].label, "For Everett & Elijah")
                XCTAssertEqual(app.buttons["schedule-request-withdraw"].exists, !reviewing)
                XCTAssertEqual(app.buttons["schedule-request-approve"].exists, reviewing)
                tap(app.buttons["schedule-request-close"], app)
            }
            tap(app.buttons["home-view-all-requests"], app)
            XCTAssertTrue(app.navigationBars["Schedule requests"].waitForExistence(timeout: 5))
            for id in ids {
                XCTAssertTrue(app.buttons["schedule-request-" + id].exists)
            }
            tap(app.buttons["schedule-request-" + ids[1]], app)
            XCTAssertEqual(app.staticTexts["swap-review-count-return"].label, "5 nights")
            tap(app.buttons["schedule-request-close"], app)
            tap(app.buttons["schedule-requests-close"], app)
            XCTAssertTrue(app.tabBars.buttons["Home"].isSelected)
            app.terminate()
        }
    }

    func testHomeRequestCountIncludesSwapsBeyondPreview() {
        let app = launch("night-swap-home-preview-overflow", now: "2026-11-30T15:00:00Z", appearance: "Dark")
        let cards = buttons("home-request-", app).allElementsBoundByIndex
        XCTAssertEqual(cards.count, 2)
        let december = cards[0], february = cards[1]
        XCTAssertEqual(december.frame.height, february.frame.height, accuracy: 0.5)
        XCTAssertEqual(february.frame.minY - december.frame.maxY, 12, accuracy: 0.5)
        XCTAssertTrue(december.label.contains("Patrick asks for, Dec 9–11, 3 nights, Alexis gets in return, Dec 2–4, 3 nights"))
        XCTAssertTrue(february.label.contains("Patrick asks for, Feb 16–17, 2 nights, Alexis gets in return, Feb 9–10, 2 nights"))
        XCTAssertTrue(cards.allSatisfy { $0.label.hasPrefix("Night swap, For Everett & Elijah") })
        let previewIDs = Set(cards.map { String($0.identifier.dropFirst("home-request-".count)) })

        let allRequests = app.buttons["home-view-all-requests"]
        XCTAssertEqual(allRequests.label, "View all (4)")
        tap(allRequests, app)
        XCTAssertTrue(app.navigationBars["Schedule requests"].waitForExistence(timeout: 5))
        let listRows = buttons("schedule-request-", app)
            .matching(NSPredicate(format: "label ENDSWITH %@", ", Pending"))
            .allElementsBoundByIndex
        XCTAssertEqual(listRows.count, 4)
        let listedIDs = Set(listRows.map { String($0.identifier.dropFirst("schedule-request-".count)) })
        XCTAssertTrue(previewIDs.isSubset(of: listedIDs))
    }
}

extension HomeFlowTests {
    /// The ten detail images reuse the same saved proposals as the eight Home row fixtures.
    private struct DetailReference {
        let folder: String
        let homeFixture: Int
        let homeRow: Int
        let monthLabel: String
        let requesterNights: [String]
        let reviewerNights: [String]
    }

    private var detailReferences: [DetailReference] {
        func nights(_ month: String, _ days: [Int]) -> [String] {
            days.map { month + String(format: "-%02d", $0) }
        }
        let dec = "2026-12", jan = "2027-01", feb = "2027-02", mar = "2027-03"
        return [
            .init(folder: "01-december-exchange", homeFixture: 0, homeRow: 0, monthLabel: "December 2026",
                  requesterNights: nights(dec, [9,10,11]), reviewerNights: nights(dec, [2,3,4])),
            .init(folder: "02-cross-month-split", homeFixture: 0, homeRow: 1, monthLabel: "Jan–Feb 2027",
                  requesterNights: nights(feb, [6,7,13,14,15]), reviewerNights: nights(jan, [29,30,31]) + nights(feb, [1,2])),
            .init(folder: "03-single-night", homeFixture: 1, homeRow: 0, monthLabel: "December 2026",
                  requesterNights: nights(dec, [15]), reviewerNights: nights(dec, [17])),
            .init(folder: "04-alexis-requests", homeFixture: 2, homeRow: 0, monthLabel: "December 2026",
                  requesterNights: nights(dec, [16,17,18]), reviewerNights: nights(dec, [23,24,25])),
            .init(folder: "05-unequal-nights", homeFixture: 3, homeRow: 0, monthLabel: "December 2026",
                  requesterNights: nights(dec, [21,22]), reviewerNights: nights(dec, [23,24,25])),
            .init(folder: "06-split-dates", homeFixture: 4, homeRow: 0, monthLabel: "December 2026",
                  requesterNights: nights(dec, [5,14,15,19]), reviewerNights: nights(dec, [7,8,17,18])),
            .init(folder: "07-across-new-year", homeFixture: 5, homeRow: 0, monthLabel: "Dec 2026–Jan 2027",
                  requesterNights: nights(dec, [31]) + nights(jan, [1,2]), reviewerNights: nights(jan, [8,9,10])),
            .init(folder: "08-three-children", homeFixture: 6, homeRow: 0, monthLabel: "March 2027",
                  requesterNights: nights(mar, [19,20,21]), reviewerNights: nights(mar, [26,27,28])),
            .init(folder: "09-waiting-for-alexis", homeFixture: 7, homeRow: 0, monthLabel: "December 2026",
                  requesterNights: nights(dec, [1]), reviewerNights: nights(dec, [3])),
            .init(folder: "10-waiting-for-patrick", homeFixture: 7, homeRow: 1, monthLabel: "December 2026",
                  requesterNights: nights(dec, [7,8]), reviewerNights: nights(dec, [14,15]))
        ]
    }

    private func openPendingDetail(_ reference: DetailReference, reviewing: Bool, appearance: String = "Dark",
                                   size: UIContentSizeCategory = .large, family: UUID = UUID(),
                                   fromList: Bool = false, failFirstSwap: Bool = false) -> (XCUIApplication, String) {
        let fixture = swapReferences[reference.homeFixture]
        let row = fixture.rows[reference.homeRow]
        let app = launch("night-swap-" + fixture.name, family: family,
                         alexis: (reviewing ? row.reviewer : row.requester) == "Alexis",
                         now: "2026-11-30T15:00:00Z", appearance: appearance, size: size, failFirstSwap: failFirstSwap)
        let matching = buttons("home-request-", app).matching(NSPredicate(format: "label BEGINSWITH %@", "Night swap, For " + row.children))
        let homeRow = matching.allElementsBoundByIndex.first {
            $0.label.replacingOccurrences(of: "\u{00a0}", with: " ").replacingOccurrences(of: "\u{202f}", with: " ")
                .contains(row.requestDates)
        } ?? matching.firstMatch
        XCTAssertTrue(homeRow.waitForExistence(timeout: 5), fixture.name)
        let id = String(homeRow.identifier.dropFirst("home-request-".count))
        if fromList {
            tap(app.buttons["home-view-all-requests"], app)
            tap(app.buttons["schedule-request-" + id], app)
        } else {
            tap(homeRow, app)
        }
        XCTAssertTrue(app.navigationBars["Swap request"].waitForExistence(timeout: 5), fixture.name)
        return (app, id)
    }

    private func verifyDetailReferences(_ references: [DetailReference], reviewing: Bool, appearance: String = "Dark",
                                        size: UIContentSizeCategory = .large) throws {
        let calendarDate = DateFormatter()
        calendarDate.calendar = Calendar(identifier: .gregorian)
        calendarDate.locale = Locale(identifier: "en_US_POSIX")
        calendarDate.timeZone = TimeZone(identifier: "America/Chicago")
        calendarDate.dateFormat = "yyyy-MM-dd"
        let spoken = DateFormatter()
        spoken.calendar = calendarDate.calendar
        spoken.locale = calendarDate.locale
        spoken.timeZone = calendarDate.timeZone
        spoken.dateStyle = .full
        for reference in references {
            let (app, _) = openPendingDetail(reference, reviewing: reviewing, appearance: appearance, size: size)
            let row = swapReferences[reference.homeFixture].rows[reference.homeRow]
            let status = reviewing ? row.requester + " requested a swap" : "Waiting for " + row.reviewer
            XCTAssertEqual(app.staticTexts["schedule-request-status"].label, status)
            XCTAssertEqual(app.staticTexts["schedule-request-children"].label, "For " + row.children)
            XCTAssertEqual(app.staticTexts["schedule-request-sender"].label, "Sent by " + row.requester + " · Nov 30")
            XCTAssertEqual(app.staticTexts["swap-review-condition"].label, "If accepted · " + reference.monthLabel)
            XCTAssertEqual(app.staticTexts["swap-review-transfer-return"].label, row.requester + " gets")
            XCTAssertEqual(app.staticTexts["swap-review-transfer-cover"].label, row.reviewer + " gets")
            XCTAssertEqual(app.staticTexts["swap-review-count-return"].label, row.requestCount)
            XCTAssertEqual(app.staticTexts["swap-review-count-cover"].label, row.returnCount)
            let primary = app.buttons[reviewing ? "schedule-request-approve" : "schedule-request-edit"]
            let secondary = app.buttons[reviewing ? "schedule-request-decline" : "schedule-request-withdraw"]
            XCTAssertEqual(primary.label, reviewing ? "Accept request" : "Edit request")
            XCTAssertEqual(secondary.label, reviewing ? "Decline request" : "Withdraw request")
            for (side, parent, dates) in [("return", row.requester, reference.requesterNights), ("cover", row.reviewer, reference.reviewerNights)] {
                for key in dates {
                    let element = app.descendants(matching: .any)["swap-review-date-" + side + "-" + key].firstMatch
                    let date = try XCTUnwrap(calendarDate.date(from: key))
                    XCTAssertTrue(element.label.contains(spoken.string(from: date)), element.label + " for " + key)
                    XCTAssertTrue(element.label.contains(parent), element.label)
                }
            }
            let toggle = app.buttons["swap-review-details"]
            XCTAssertEqual(toggle.label, "Night-by-night changes")
            XCTAssertEqual(toggle.value as? String, "Collapsed")
            let role = reviewing ? "reviewer" : "sender"
            let suffix = "--" + appearance.lowercased() + "-\(Int(app.frame.width))pt" + (size == .large ? "" : "-ax")
            capture("swap-details--" + reference.folder + "--" + role + "-collapsed" + suffix, app)
            tap(toggle, app)
            XCTAssertEqual(toggle.value as? String, "Expanded")
            let keys = (reference.requesterNights + reference.reviewerNights).sorted()
            let changes = custodyElements("swap-review-night-", app).allElementsBoundByIndex
            XCTAssertEqual(changes.map(\.identifier), keys.map { "swap-review-night-" + $0 })
            for (key, change) in zip(keys, changes) {
                let givesToRequester = reference.requesterNights.contains(key)
                let current = givesToRequester ? row.reviewer : row.requester
                let proposed = givesToRequester ? row.requester : row.reviewer
                let description = change.label
                guard let from = description.range(of: "Scheduled with " + current),
                      let to = description.range(of: proposed + " if accepted") else {
                    XCTFail(description + " missing caregivers for " + key)
                    continue
                }
                XCTAssertLessThan(to.lowerBound, from.lowerBound, description)
            }
            capture("swap-details--" + reference.folder + "--" + role + "-expanded" + suffix, app)
            tap(toggle, app)
            XCTAssertEqual(toggle.value as? String, "Collapsed")
            tap(app.buttons["schedule-request-close"], app)
            XCTAssertTrue(app.buttons["home-view-all-requests"].exists)
            app.terminate()
        }
    }

    func testPendingSwapDetailSenderReferences() throws {
        try verifyDetailReferences(detailReferences, reviewing: false)
    }

    func testPendingSwapDetailReviewerReferences() throws {
        try verifyDetailReferences(detailReferences, reviewing: true)
    }

    func testPendingSwapDetailLightAndDynamicType() throws {
        try verifyDetailReferences([detailReferences[0]], reviewing: true, appearance: "Light")
        try verifyDetailReferences([detailReferences[6]], reviewing: false, size: .accessibilityLarge)
    }

    func testFebruaryPendingSwapHeaderAndByline() throws {
        try verifyPendingHeader(reviewing: false)
    }

    func testLongNameReviewerPendingHeaderAndBylineAtAccessibilitySize() throws {
        try verifyPendingHeader(reviewing: true)
    }

    private func verifyPendingHeader(reviewing: Bool) throws {
        let app = launch(reviewing ? "night-swap-header-long-names" : "night-swap-header",
                         alexis: reviewing, now: "2026-11-30T15:00:00Z", appearance: "Dark",
                         size: reviewing ? .accessibilityLarge : .large)
        tap(buttons("home-request-", app).firstMatch, app)
        XCTAssertTrue(app.navigationBars["Swap request"].waitForExistence(timeout: 5))
        let requester = reviewing ? "Alexandria Rosemarie" : "Patrick"
        let reviewer = reviewing ? "Alexis Madeleine" : "Alexis"
        let children = reviewing ? "Alexandra Rose & Christopher James" : "Everett & Elijah"
        let status = app.staticTexts["schedule-request-status"]
        let scope = app.staticTexts["schedule-request-children"]
        let condition = app.staticTexts["swap-review-condition"]
        let disclosure = app.buttons["swap-review-details"]
        let footer = app.staticTexts["schedule-request-sender"]
        let primary = app.buttons[reviewing ? "schedule-request-approve" : "schedule-request-edit"]
        let secondary = app.buttons[reviewing ? "schedule-request-decline" : "schedule-request-withdraw"]
        XCTAssertEqual(status.label, reviewing ? requester + " requested a swap" : "Waiting for " + reviewer)
        XCTAssertEqual(scope.label, "For " + children)
        XCTAssertEqual(condition.label, "If accepted · February 2028")
        XCTAssertEqual(footer.label, "Sent by " + requester + " · Nov 29")
        XCTAssertEqual(status.frame.minX, scope.frame.minX, accuracy: 1)
        XCTAssertEqual(status.frame.minX, footer.frame.minX, accuracy: 1)
        XCTAssertLessThanOrEqual(scope.frame.maxY, condition.frame.minY)
        for (side, parent, nights) in [("return", requester, [16, 17]), ("cover", reviewer, [9, 10])] {
            XCTAssertEqual(app.staticTexts["swap-review-transfer-" + side].label, parent + " gets")
            XCTAssertEqual(app.staticTexts["swap-review-count-" + side].label, "2 nights")
            let expected = nights.map { "swap-review-date-" + side + "-2028-02-" + String(format: "%02d", $0) }
            XCTAssertEqual(custodyElements("swap-review-date-" + side + "-", app).allElementsBoundByIndex.map(\.identifier), expected)
        }
        XCTAssertLessThanOrEqual(disclosure.frame.maxY, footer.frame.minY)
        let prefix = reviewing ? "pending-header-reviewer-large" : "pending-header-february-sender"
        capture(prefix + "-collapsed", app)
        tap(disclosure, app)
        XCTAssertEqual(disclosure.value as? String, "Expanded")
        let transfers = custodyElements("swap-review-night-", app).allElementsBoundByIndex
        XCTAssertEqual(transfers.count, 4)
        let last = try XCTUnwrap(transfers.last)
        XCTAssertEqual(last.identifier, "swap-review-night-2028-02-17")
        let scroll = app.scrollViews["swap-review-scroll"]
        for _ in 0..<8 where !secondary.isHittable { scroll.swipeUp() }
        XCTAssertTrue(secondary.isHittable)
        XCTAssertLessThanOrEqual(last.frame.maxY, footer.frame.minY)
        XCTAssertLessThanOrEqual(footer.frame.maxY, primary.frame.minY)
        XCTAssertLessThanOrEqual(primary.frame.maxY, secondary.frame.minY)
        capture(prefix + "-expanded", app)
        tap(app.buttons["schedule-request-close"], app)
        XCTAssertTrue(app.tabBars.buttons["Home"].isSelected)
        XCTAssertTrue(app.buttons["home-view-all-requests"].waitForExistence(timeout: 5))
    }

    func testPendingSwapDetailNarrowWidth() throws {
        try verifyDetailReferences([detailReferences[1], detailReferences[5]], reviewing: true)
    }

    /// Reproduce the nine handoff screens using the same saved request and the month picker.
    func testPendingSwapEditSaveCancel() {
        let family = UUID()
        let (app, id) = openPendingDetail(detailReferences[0], reviewing: false, family: family)
        let initialByline = app.staticTexts["schedule-request-sender"].label
        capture("edit--01-entry", app)
        tap(app.buttons["schedule-request-edit"], app)
        XCTAssertTrue(app.navigationBars["Edit swap request"].exists)
        let primary = app.buttons["swap-primary"]
        XCTAssertEqual(primary.label, "Review changes")
        XCTAssertFalse(primary.isEnabled)
        capture("edit--02-prefilled-editor", app)

        tap(app.buttons["swap-children"], app)
        XCTAssertEqual(buttons("event-child-", app).count, 2)
        capture("edit--08-children", app)
        tap(app.buttons["swap-picker-done"], app)
        XCTAssertFalse(primary.isEnabled)

        tap(app.buttons["swap-edit-nights-return"], app)
        XCTAssertTrue(app.navigationBars["Requested nights"].exists)
        for key in ["09", "10", "11"] {
            let night = app.buttons["swap-night-2026-12-" + key]
            XCTAssertTrue(night.isSelected)
            XCTAssertTrue(night.label.contains("Alexis"), night.label)
        }
        capture("edit--03-requested-nights", app)
        tap(app.buttons["swap-picker-done"], app)
        XCTAssertFalse(primary.isEnabled)
        tap(app.buttons["swap-edit-nights-cover"], app)
        XCTAssertTrue(app.navigationBars["Return nights"].exists)
        let removed = app.buttons["swap-night-2026-12-04"]
        XCTAssertTrue(removed.isSelected)
        XCTAssertTrue(removed.label.contains("Patrick"), removed.label)
        tap(removed, app)
        XCTAssertFalse(removed.isSelected)
        capture("edit--04-return-nights", app)
        tap(app.buttons["swap-picker-done"], app)
        XCTAssertTrue(primary.isEnabled)
        XCTAssertEqual(app.staticTexts["swap-review-count-return"].label, "3 nights")
        XCTAssertEqual(app.staticTexts["swap-review-count-cover"].label, "2 nights")
        capture("edit--05-changed-editor", app)
        tap(primary, app)
        XCTAssertTrue(app.navigationBars["Review changes"].exists)
        XCTAssertTrue(app.staticTexts["Removed from swap"].exists)
        XCTAssertTrue(app.staticTexts["Fri, Dec 4 stays with Patrick."].exists)
        XCTAssertEqual(primary.label, "Save changes")
        capture("edit--06-review-changes", app)
        tap(app.buttons["swap-review-details"], app)
        let transferIDs = custodyElements("swap-review-night-", app).allElementsBoundByIndex.map(\.identifier)
        XCTAssertEqual(transferIDs, ["02", "03", "09", "10", "11"].map { "swap-review-night-2026-12-" + $0 })
        capture("edit--09-expanded-review", app)
        tap(primary, app)
        let edit = app.buttons["schedule-request-edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["schedule-request-sender"].label, initialByline)
        XCTAssertEqual(app.staticTexts["swap-review-count-cover"].label, "2 nights")
        capture("edit--07-saved-request", app)
        tap(app.buttons["schedule-request-close"], app)
        XCTAssertTrue(app.buttons["home-request-" + id].exists)
        app.terminate()

        let reviewer = launch("night-swap-" + swapReferences[0].name, family: family, alexis: true,
                              now: "2026-11-30T15:00:00Z", appearance: "Dark")
        tap(reviewer.buttons["home-request-" + id], reviewer)
        XCTAssertEqual(reviewer.staticTexts["swap-review-count-return"].label, "3 nights")
        XCTAssertEqual(reviewer.staticTexts["swap-review-count-cover"].label, "2 nights")
        XCTAssertFalse(reviewer.descendants(matching: .any)["swap-review-date-cover-2026-12-04"].firstMatch.exists)
    }

    func testPendingSwapEditCancelsPickersDiscardsOrSavesOnlyChildren() {
        let (app, _) = openPendingDetail(detailReferences[0], reviewing: false, fromList: true)
        let edit = app.buttons["schedule-request-edit"]
        let primary = app.buttons["swap-primary"]
        let cancel = app.buttons["swap-edit-cancel"]
        let elijah = buttons("event-child-", app, label: "Elijah").firstMatch
        tap(edit, app)
        tap(app.buttons["swap-edit-nights-cover"], app)
        tap(app.buttons["swap-night-2026-12-04"], app)
        tap(cancel, app)
        XCTAssertEqual(app.staticTexts["swap-review-count-cover"].label, "3 nights")
        XCTAssertFalse(primary.isEnabled)
        tap(app.buttons["swap-children"], app)
        tap(elijah, app)
        tap(cancel, app)
        XCTAssertFalse(primary.isEnabled)

        tap(app.buttons["swap-children"], app)
        tap(elijah, app)
        tap(app.buttons["swap-picker-done"], app)
        XCTAssertTrue(primary.isEnabled)
        tap(primary, app)
        tap(app.buttons["swap-edit-back"], app)
        XCTAssertTrue(primary.isEnabled)
        let navigation = app.navigationBars["Edit swap request"]
        let grabber = navigation.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0))
            .withOffset(.init(dx: 0, dy: -4))
        grabber.press(forDuration: 0.1, thenDragTo: grabber.withOffset(.init(dx: 0, dy: 220)))
        tap(app.alerts.buttons["Keep editing"], app)
        XCTAssertTrue(primary.isEnabled)
        tap(cancel, app)
        tap(app.buttons["Discard changes"], app)
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["schedule-request-children"].label, "For Everett & Elijah")
        tap(edit, app)
        XCTAssertFalse(primary.isEnabled)
        tap(app.buttons["swap-children"], app)
        tap(elijah, app)
        tap(app.buttons["swap-picker-done"], app)
        tap(primary, app)
        tap(primary, app)
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["schedule-request-children"].label, "For Everett")
        XCTAssertEqual(app.staticTexts["swap-review-count-return"].label, "3 nights")
        XCTAssertEqual(app.staticTexts["swap-review-count-cover"].label, "3 nights")
    }

    func testPendingSwapEditExcludesOwnNightsButRejectsOtherReservationAndRetriesSave() {
        let (app, _) = openPendingDetail(detailReferences[0], reviewing: false, failFirstSwap: true)
        tap(app.buttons["schedule-request-edit"], app)
        tap(app.buttons["swap-edit-nights-return"], app)
        let grid = app.scrollViews["swap-edit-scroll"]
        let next = grid.buttons["Next month"], previous = grid.buttons["Previous month"]
        for _ in 0..<2 { tap(next, app) }
        let conflict = app.buttons["swap-night-2027-02-06"]
        XCTAssertFalse(conflict.isSelected)
        tap(conflict, app)
        XCTAssertTrue(app.descendants(matching: .any)["swap-unavailable-banner"].firstMatch.waitForExistence(timeout: 3))
        XCTAssertFalse(conflict.isSelected)
        for _ in 0..<2 { tap(previous, app) }
        let dec11 = app.buttons["swap-night-2026-12-11"]
        XCTAssertTrue(dec11.isSelected)
        tap(dec11, app)
        tap(app.buttons["swap-picker-done"], app)
        XCTAssertEqual(app.staticTexts["swap-review-count-cover"].label, "3 nights")
        let primary = app.buttons["swap-primary"]
        tap(primary, app)
        tap(primary, app)
        XCTAssertTrue(app.staticTexts["swap-validation"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["Review changes"].exists)
        XCTAssertEqual(app.staticTexts["swap-review-count-return"].label, "2 nights")
        tap(primary, app)
        XCTAssertTrue(app.buttons["schedule-request-edit"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["swap-review-count-return"].label, "2 nights")
    }

    func testPendingSwapEditPickerAndReviewAtLargeTypeInLightAppearance() {
        let (app, _) = openPendingDetail(detailReferences[0], reviewing: false, appearance: "Light", size: .accessibilityLarge)
        tap(app.buttons["schedule-request-edit"], app)
        tap(app.buttons["swap-edit-nights-cover"], app)
        tap(app.buttons["swap-night-2026-12-04"], app)
        tap(app.buttons["swap-picker-done"], app)
        let primary = app.buttons["swap-primary"]
        tap(primary, app)
        let disclosure = app.buttons["swap-review-details"]
        tap(disclosure, app)
        XCTAssertEqual(disclosure.value as? String, "Expanded")
        XCTAssertEqual(custodyElements("swap-review-night-", app).count, 5)
        let lastNight = custodyElements("swap-review-night-2026-12-11", app).firstMatch
        let scroll = app.scrollViews["swap-edit-scroll"]
        for _ in 0..<10 where !lastNight.isHittable || lastNight.frame.maxY > primary.frame.minY { scroll.swipeUp() }
        XCTAssertLessThanOrEqual(lastNight.frame.maxY, primary.frame.minY)
        XCTAssertTrue(lastNight.isHittable)
        capture("large-light-edit-review", app)
        tap(primary, app)
        XCTAssertTrue(app.buttons["schedule-request-edit"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["swap-review-count-cover"].label, "2 nights")
    }

    func testPendingSwapEditRemovedNightNamesOriginalChildrenWhenTheirCurrentAssignmentsDiffer() {
        let app = launch("night-swap-split-current-assignment", now: "2026-11-30T15:00:00Z", appearance: "Dark")
        tap(buttons("home-request-", app).firstMatch, app)
        tap(app.buttons["schedule-request-edit"], app)
        tap(app.buttons["swap-children"], app)
        tap(buttons("event-child-", app, label: "Everett").firstMatch, app)
        tap(app.buttons["swap-picker-done"], app)
        tap(app.buttons["swap-edit-nights-return"], app)
        let removed = app.buttons["swap-night-2026-12-09"]
        XCTAssertTrue(removed.isSelected)
        tap(removed, app)
        let replacement = buttons("swap-night-2026-12-", app)
            .matching(NSPredicate(format: "value == %@ AND identifier != %@", "Available", removed.identifier)).firstMatch
        tap(replacement, app)
        tap(app.buttons["swap-picker-done"], app)
        tap(app.buttons["swap-primary"], app)
        XCTAssertTrue(app.staticTexts["For Elijah"].exists)
        XCTAssertTrue(app.staticTexts["Everett · Wed, Dec 9 stays with Patrick."].exists)
        XCTAssertTrue(app.staticTexts["Elijah · Wed, Dec 9 stays with Alexis."].exists)
    }

    func testPendingSwapEditRevalidatesBothLegsWhenChildrenChange() {
        let app = launch("night-swap-split-current-assignment", now: "2026-11-30T15:00:00Z", appearance: "Dark")
        tap(buttons("home-request-", app).firstMatch, app)
        tap(app.buttons["schedule-request-edit"], app)
        let primary = app.buttons["swap-primary"]
        let children = app.buttons["swap-children"]
        func toggleChild(_ name: String) {
            tap(children, app)
            tap(buttons("event-child-", app, label: name).firstMatch, app)
            tap(app.buttons["swap-picker-done"], app)
        }
        // Everett's confirmed Dec 9 assignment changed after the shared request was submitted.
        toggleChild("Elijah")
        XCTAssertFalse(primary.isEnabled)
        toggleChild("Elijah")
        toggleChild("Everett")
        XCTAssertTrue(primary.isEnabled)
        tap(primary, app)
        tap(primary, app)
        XCTAssertTrue(app.buttons["schedule-request-edit"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["schedule-request-children"].label, "For Elijah")
    }

    func testPendingSwapDecisionsFromHomeAndList() {
        let reference = detailReferences[2]
        for (decision, result) in [("approve", "Accepted"), ("decline", "Declined"), ("withdraw", "Withdrawn")] {
            let family = UUID()
            let (app, id) = openPendingDetail(reference, reviewing: decision != "withdraw", family: family,
                                              fromList: decision == "decline")
            tap(app.buttons["schedule-request-" + decision], app)
            if decision == "withdraw" {
                tap(app.alerts.buttons["Withdraw request"], app)
                XCTAssertTrue(app.staticTexts["request-withdrawn-confirmation"].waitForExistence(timeout: 5))
            } else if decision == "approve" {
                let confirmation = app.staticTexts["swap-accepted-confirmation"]
                XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
                XCTAssertTrue(confirmation.label.contains("2 nights updated"), confirmation.label)
            } else {
                let status = app.staticTexts["schedule-request-status"]
                let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS[c] %@", result), object: status)
                XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
            }
            app.terminate()
            let other = launch("night-swap-" + swapReferences[reference.homeFixture].name, family: family,
                               alexis: decision == "withdraw", now: "2026-11-30T15:00:00Z", appearance: "Dark")
            XCTAssertFalse(other.buttons["home-request-" + id].exists)
            tap(other.buttons["home-view-all-requests"], other)
            let historyRow = other.buttons["schedule-request-" + id]
            XCTAssertTrue(historyRow.label.localizedCaseInsensitiveContains(result), historyRow.label)
            tap(historyRow, other)
            XCTAssertFalse(other.buttons["schedule-request-edit"].exists || other.buttons["schedule-request-approve"].exists)
            other.terminate()
        }
    }
}

extension HomeFlowTests {
    func testPendingSwapDisclosesDifferentCurrentParentsByChild() {
        let app = launch("night-swap-split-current-assignment", alexis: true,
                         now: "2026-11-30T15:00:00Z", appearance: "Dark")
        tap(buttons("home-request-", app).firstMatch, app)
        tap(app.buttons["swap-review-details"], app)
        let split = custodyElements("swap-review-night-2026-12-09", app).allElementsBoundByIndex.map(\.label)
        XCTAssertEqual(split.count, 1)
        XCTAssertFalse(split[0].contains("Everett"))
        XCTAssertTrue(split[0].contains("Elijah only"))
        XCTAssertTrue(split[0].contains("Patrick if accepted. Scheduled with Alexis"))
        XCTAssertEqual(custodyElements("swap-review-night-2026-12-02", app).count, 1)
        XCTAssertEqual(app.staticTexts["swap-review-count-return"].label, "1 night")
    }

    func testExpandedDecemberSwapListsOnlyChildrenWhoseNightChanges() throws {
        let affectedNights = [
            ("02", "Wednesday", "Everett only", "Alexis", "Patrick"),
            ("03", "Thursday", "Everett and Elijah", "Alexis", "Patrick"),
            ("04", "Friday", "Everett and Elijah", "Alexis", "Patrick"),
            ("09", "Wednesday", "Everett only", "Patrick", "Alexis"),
            ("10", "Thursday", "Everett and Elijah", "Patrick", "Alexis"),
            ("11", "Friday", "Everett and Elijah", "Patrick", "Alexis")
        ]
        let family = UUID()
        for reviewer in [false, true] {
            let app = launch("night-swap-night-by-night", family: family, alexis: reviewer,
                             now: "2026-11-30T15:00:00Z", appearance: reviewer ? "Light" : "Dark")
            tap(buttons("home-request-", app).firstMatch, app)
            let toggle = app.buttons["swap-review-details"]
            XCTAssertEqual(toggle.value as? String, "Collapsed")
            tap(toggle, app)
            XCTAssertEqual(toggle.value as? String, "Expanded")
            let rows = custodyElements("swap-review-night-", app).allElementsBoundByIndex
            XCTAssertEqual(rows.map(\.identifier), affectedNights.map { "swap-review-night-2026-12-" + $0.0 })
            for ((day, weekday, children, recipient, current), row) in zip(affectedNights, rows) {
                let label = row.label
                let date = "\(weekday), December \(try XCTUnwrap(Int(day))), 2026"
                XCTAssertTrue(label.hasPrefix(date), label)
                let names = try XCTUnwrap(label.range(of: children), label)
                let transition = try XCTUnwrap(label.range(of: recipient + " if accepted. Scheduled with " + current), label)
                XCTAssertLessThan(names.lowerBound, transition.lowerBound, label)
                if children == "Everett only" { XCTAssertFalse(label.contains("Elijah"), label) }
            }
            let footer = app.staticTexts["schedule-request-sender"]
            XCTAssertEqual(footer.label, "Sent by Patrick · Nov 30")
            XCTAssertLessThanOrEqual(try XCTUnwrap(rows.last).frame.maxY, footer.frame.minY)
            let primary = app.buttons[reviewer ? "schedule-request-approve" : "schedule-request-edit"]
            let secondary = app.buttons[reviewer ? "schedule-request-decline" : "schedule-request-withdraw"]
            XCTAssertLessThanOrEqual(footer.frame.maxY, primary.frame.minY)
            XCTAssertLessThanOrEqual(primary.frame.maxY, secondary.frame.minY)
            capture(reviewer ? "December-night-changes-reviewer-light" : "December-night-changes-sender-dark", app)
            tap(toggle, app)
            XCTAssertEqual(toggle.value as? String, "Collapsed")
            XCTAssertEqual(custodyElements("swap-review-night-", app).count, 0)
            tap(app.buttons["schedule-request-close"], app)
            XCTAssertTrue(app.tabBars.buttons["Home"].isSelected)
            app.terminate()
        }
    }

    func testExpandedSwapKeepsTwoTransitionsUnderOneDate() throws {
        let app = launch("night-swap-night-by-night-pairs", now: "2026-11-30T15:00:00Z", appearance: "Dark")
        tap(buttons("home-request-", app).firstMatch, app)
        tap(app.buttons["swap-review-details"], app)
        let rows = custodyElements("swap-review-night-", app).allElementsBoundByIndex
        XCTAssertEqual(rows.map(\.identifier), ["swap-review-night-2026-12-02", "swap-review-night-2026-12-09"])
        let first = try XCTUnwrap(rows.first).label
        let date = "Wednesday, December 2, 2026"
        XCTAssertEqual(first.components(separatedBy: date).count, 2, "The date must be announced exactly once")
        let childrenAndTransfers = ["Everett. Alexis if accepted. Scheduled with Patrick.",
                                    "Elijah. Alexis if accepted. No overnight assigned."]
        var remainder = first[...]
        for text in [date] + childrenAndTransfers {
            let match = try XCTUnwrap(remainder.range(of: text), first)
            remainder = remainder[match.upperBound...]
        }
        capture("Same-night-different-child-transfers", app)
    }

    #if compiler(>=6.4)
    func testVoiceOverSpeaksPendingSwapDatesRecipientsAndDisclosureState() throws {
        guard #available(iOS 27, *) else { throw XCTSkip("VoiceOver automation requires iOS 27.") }
        let service = XCUIDevice.shared.voiceOverService
        let initiallyEnabled = service.isEnabled
        addTeardownBlock { @MainActor in
            if initiallyEnabled && !service.isEnabled { try service.enable() }
            if !initiallyEnabled && service.isEnabled { try service.disable() }
        }
        if initiallyEnabled { try service.disable() }
        let (app, _) = openPendingDetail(detailReferences[0], reviewing: true)
        try service.enable()
        func focus(_ element: XCUIElement) throws -> String {
            element.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap()
            return try service.currentSpeech().utterance.lowercased()
        }
        let status = app.staticTexts["schedule-request-status"]
        var spoken = [try focus(status)]
        for _ in 0..<24 {
            let utterance = try service.moveForward().utterance.lowercased()
            spoken.append(utterance)
            if utterance.contains("decline request") { break }
        }
        let order = ["patrick requested a swap", "for everett", "if accepted", "december 2026",
                     "patrick gets", "3 nights", "wednesday, december 9", "thursday, december 10", "friday, december 11",
                     "alexis gets", "3 nights", "wednesday, december 2", "thursday, december 3", "friday, december 4",
                     "night-by-night changes", "sent by patrick", "accept request", "decline request"]
        let transcript = spoken.joined(separator: "\n")
        var remainder = transcript[...]
        for part in order {
            let match = try XCTUnwrap(remainder.range(of: part), "Expected \(part) in VoiceOver navigation order.\n" + transcript)
            remainder = remainder[match.upperBound...]
        }
        let speech = XCTAttachment(string: transcript)
        speech.name = "Pending reviewer VoiceOver order"
        speech.lifetime = .keepAlways
        add(speech)
        for (side, day, recipient) in [("return","09","patrick"), ("cover","02","alexis")] {
            let square = app.descendants(matching: .any)["swap-review-date-" + side + "-2026-12-" + day].firstMatch
            let utterance = try focus(square)
            for word in ["wednesday", "december", day == "09" ? "9" : "2", "2026", recipient] {
                XCTAssertTrue(utterance.contains(word), utterance)
            }
        }
        let disclosure = app.buttons["swap-review-details"]
        XCTAssertTrue(try focus(disclosure).contains("collapsed"))
        disclosure.doubleTap()
        let firstNight = app.descendants(matching: .any)["swap-review-night-2026-12-02"].firstMatch
        XCTAssertTrue(firstNight.waitForExistence(timeout: 5))
        XCTAssertTrue(try focus(disclosure).contains("expanded"))
        let firstChange = try service.moveForward().utterance.lowercased()
        var changeSpeech = firstChange[...]
        for part in ["wednesday, december 2", "everett", "elijah", "alexis if accepted", "scheduled with patrick"] {
            let match = try XCTUnwrap(changeSpeech.range(of: part), firstChange)
            changeSpeech = changeSpeech[match.upperBound...]
        }
        let nextChange = try service.moveForward().utterance.lowercased()
        XCTAssertTrue(nextChange.contains("thursday, december 3"), nextChange)
    }
    #endif
}

extension HomeFlowTests {
    func testExpandedCrossMonthSwapScrollsToFinalNightAndDecisionAtLargeType() {
        let (app, _) = openPendingDetail(detailReferences[1], reviewing: true, size: .accessibilityLarge)
        let scroll = app.scrollViews["swap-review-scroll"]
        func show(_ element: XCUIElement) {
            XCTAssertTrue(element.waitForExistence(timeout: 5))
            for _ in 0..<12 {
                let visible = scroll.frame.intersection(app.frame)
                if element.isHittable && visible.contains(element.frame) { return }
                // Visit the rows in reading order. Offscreen AX frames can be stale after expansion.
                let from = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
                let to = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.40))
                from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.15)
            }
            XCTAssertTrue(element.isHittable && scroll.frame.intersection(app.frame).contains(element.frame), element.description)
        }
        let toggle = app.buttons["swap-review-details"]
        show(toggle)
        toggle.tap()
        let final = app.descendants(matching: .any)["swap-review-night-2027-02-15"].firstMatch
        show(final)
        XCTAssertTrue(final.label.hasPrefix("Monday, February 15, 2027"), final.label)
        XCTAssertTrue(final.label.contains("Patrick if accepted. Scheduled with Alexis"), final.label)
        let decline = app.buttons["schedule-request-decline"]
        let accept = app.buttons["schedule-request-approve"]
        show(accept)
        show(decline)
        XCTAssertTrue(accept.isHittable)
        accept.tap()
        let confirmation = app.staticTexts["swap-accepted-confirmation"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        XCTAssertTrue(confirmation.label.contains("10 nights updated"))
    }
}
