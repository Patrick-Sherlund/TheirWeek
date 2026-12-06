import Foundation
import Testing
@testable import TheirWeek

struct HomeSnapshotTests {
    private let day = FamilyDay(zone: TimeZone(identifier: "America/Chicago")!)
    private let family = "test-family"
    private let parents = [
        CalendarMonthParent(id: "p", name: "Patrick", isSelf: true, isSage: false),
        CalendarMonthParent(id: "a", name: "Alexis", isSelf: false, isSage: true)
    ]

    private func clock(_ date: String, hour: Int) -> Date {
        day.eventTime(on: day.date(date)!, minute: hour * 60)
    }

    private func record(_ kind: String, _ id: String, _ payload: [String: String]) -> FamilyRecord {
        var record = FamilyRecord(kind: kind, payload: payload)
        record.id = id
        record.familyID = family
        record.author = "p"
        record.createdAt = clock("2026-11-20", hour: 12)
        return record
    }

    private func timedEvent(_ id: String, on date: String, from start: Int, until end: Int) -> FamilyRecord {
        record("event", id, ["date": date, "allDay": "false", "minute": String(start), "endMinute": String(end)])
    }

    private var children: [FamilyRecord] {
        [record("child", "c1", ["firstName": "Mary Jo"]), record("child", "c2", ["firstName": "Elijah"])]
    }

    private var cycle: CustodyCycle {
        CustodyCycle(pattern: .custom, anchor: "2026-11-22", zoneID: day.calendar.timeZone.identifier,
                     parentA: "p", parentB: "a", startsWithA: true, alternateChoiceA: false,
                     blocks: [.init(firstParent: true, days: 3), .init(firstParent: false, days: 4)], handoffMinute: 540)
    }

    private func agreements() throws -> [FamilyRecord] {
        try children.map { child in
            record("proposal", "cycle-" + child.id, ["type": "cycle", "status": "approved", "child": child.id,
                 "start": cycle.anchor, "cycle": try cycle.encoded(), "proposer": "p", "recipient": "a", "baseRevision": "1"])
        }
    }

    private func snapshot(_ records: [FamilyRecord], account: String = "p", date: String = "2026-11-25",
                          hour: Int = 12, device: [String: CustodyCycle] = [:]) -> HomeSnapshot {
        HomeSnapshot(now: clock(date, hour: hour), zone: day.calendar.timeZone, familyID: family, accountID: account,
                     parents: parents, records: children + records, deviceCycles: device)
    }

    private func swapRow(_ request: FamilyRecord, viewer: String = "p", now: Date? = nil) -> HomeNightSwap? {
        let participants = parents.map {
            CalendarMonthParent(id: $0.id, name: $0.name, isSelf: $0.id == viewer, isSage: $0.isSage)
        }
        return HomeNightSwap(record: request, parents: participants, children: children.map(CustodySetupChild.init),
                             day: day, now: now ?? clock("2026-11-30", hour: 8), locale: Locale(identifier: "en_US"))
    }

    private func swapRequest(first: Set<String>, second: Set<String>, firstParent: String = "p",
                             sender: String = "p") throws -> FamilyRecord {
        let other = firstParent == "p" ? "a" : "p"
        let fields = try SwapNights(taking: first, giving: second).fields(takerID: firstParent, otherID: other)
        var request = record("proposal", "swap-id", fields)
        request.payload["type"] = "swap"
        request.payload["status"] = "pending"
        request.payload["childIDs"] = #"["c2","c1"]"#
        request.payload["proposer"] = sender
        request.payload["recipient"] = sender == "p" ? "a" : "p"
        return request
    }

    @Test(arguments: ["p", "a"])
    func pendingHomeSwapUsesProposedCaregiverAndStableChildOrder(viewer: String) throws {
        var request = try swapRequest(first: ["2026-12-23","2026-12-24","2026-12-25"],
                                      second: ["2026-12-21","2026-12-22"], firstParent: "a")
        let row = try #require(swapRow(request, viewer: viewer))
        #expect(row.id == request.id)
        #expect(row.requester.parent.id == "p" && row.reviewer.parent.id == "a")
        #expect(row.requester.datesLabel == "Dec 21–22" && row.requester.nightCount == 2)
        #expect(row.reviewer.datesLabel == "Dec 23–25" && row.reviewer.nightCount == 3)
        #expect(row.yearSubtitle == nil)
        #expect(row.childrenLabel == "Mary Jo & Elijah")
        let detail = try #require(SwapReviewPlan(submitted: request, day: day, parents: parents, childNames: [:]))
        #expect(detail.nights.filter { $0.proposed?.id == row.requester.parent.id }.map(\.id) == ["2026-12-21", "2026-12-22"])
        #expect(detail.nights.filter { $0.proposed?.id == row.reviewer.parent.id }.count == row.reviewer.nightCount)
        request.payload["proposer"] = "a"
        request.payload["recipient"] = "p"
        let reversed = try #require(swapRow(request, viewer: viewer))
        #expect(reversed.requester.parent.name == "Alexis" && reversed.requester.datesLabel == row.reviewer.datesLabel)
        #expect(reversed.reviewer.parent.name == "Patrick" && reversed.reviewer.datesLabel == row.requester.datesLabel)
    }

    @Test func pendingSwapCompactsRunsResetsMonthPerParentAndDeduplicatesNights() throws {
        var request = try swapRequest(first: ["2026-12-05","2026-12-14","2026-12-15","2026-12-19"],
                                      second: ["2026-12-07","2026-12-08","2026-12-17","2026-12-18"])
        // Some older records repeat a night within its leg. It only contributes one night.
        request.payload["firstNights"] = #"["2026-12-05","2026-12-19","2026-12-15","2026-12-14","2026-12-05"]"#
        let row = try #require(swapRow(request))
        #expect(row.requester.ranges == ["Dec 5","14–15","19"])
        #expect(row.reviewer.ranges == ["Dec 7–8","17–18"])
        #expect(row.requester.nightCount == 4 && row.reviewer.nightCount == 4)
        #expect(SwapNights(payload: request.payload) == nil)
        request.payload["returnNights"] = #"["2026-12-07","2026-12-05"]"#
        #expect(swapRow(request) == nil)
    }

    @Test func yearContextUsesTheFamilysDateAndAnInclusiveCrossMonthRun() throws {
        let request = try swapRequest(first: ["2027-02-06","2027-02-07","2027-02-13","2027-02-14","2027-02-15"],
                                      second: ["2027-01-29","2027-01-30","2027-01-31","2027-02-01","2027-02-02"])
        let newYearUTC = try Date("2027-01-01T01:00:00Z", strategy: .iso8601)
        let row = try #require(swapRow(request, now: newYearUTC))
        #expect(row.yearSubtitle == "Jan–Feb 2027")
        #expect(row.requester.datesLabel == "Feb 6–7, 13–15")
        #expect(row.reviewer.datesLabel == "Jan 29–Feb 2")
        #expect(row.requester.nightCount == 5 && row.reviewer.nightCount == 5)
        #expect(swapRow(request, now: clock("2027-01-01", hour: 0))?.yearSubtitle == nil)
        let acrossMonthThenGap = try swapRequest(first: ["2027-01-31","2027-02-01","2027-02-02","2027-02-08","2027-02-09"],
                                                 second: ["2027-02-06"])
        #expect(swapRow(acrossMonthThenGap)?.requester.datesLabel == "Jan 31–Feb 2, 8–9")
        let march = try swapRequest(first: ["2027-03-13","2027-03-14","2027-03-15"], second: ["2027-03-21"])
        #expect(swapRow(march)?.yearSubtitle == "Mar 2027")
        #expect(swapRow(march)?.requester.datesLabel == "Mar 13–15")
    }

    @Test func swapSpanningTwoYearsLabelsDatesOnBothSides() throws {
        let request = try swapRequest(first: ["2026-12-31","2027-01-01","2027-01-02"],
                                      second: ["2027-01-08","2027-01-09","2027-01-10"],
                                      firstParent: "a", sender: "a")
        let row = try #require(swapRow(request))
        #expect(row.yearSubtitle == nil)
        #expect(row.requester.datesLabel == "Dec 31, 2026–Jan 2, 2027")
        #expect(row.reviewer.datesLabel == "Jan 8–10, 2027")
        #expect(row.requester.nightCount == 3 && row.reviewer.nightCount == 3)
    }

    @Test func legacySingleNightSwapRetainsItsRecordedAssignmentsAndChild() throws {
        var legacy = record("proposal", "legacy", ["type":"swap", "status":"pending", "child":"c1",
            "start":"2026-12-17", "returnNight":"2026-12-15", "replacement":"a", "returnReplacement":"p"])
        let row = try #require(swapRow(legacy))
        #expect(row.requester.datesLabel == "Dec 15" && row.requester.nightCount == 1)
        #expect(row.reviewer.datesLabel == "Dec 17" && row.reviewer.nightCount == 1)
        #expect(row.childrenLabel == "Mary Jo")
        legacy.payload["status"] = "approved"
        #expect(swapRow(legacy) == nil)
    }

    @Test func relativeLabelsUseTheFamilysCivilDateAcrossUTCMidnight() throws {
        let locale = Locale(identifier: "en_US")
        let now = try Date("2026-11-27T17:00:00Z", strategy: .iso8601)
        let thursday = try Date("2026-11-26T22:30:00Z", strategy: .iso8601)
        let wednesday = try Date("2026-11-26T00:00:00Z", strategy: .iso8601)
        #expect(day.homeDate(thursday, relativeTo: now, locale: locale) == "Yesterday")
        #expect(day.homeDate(wednesday, relativeTo: now, locale: locale).contains("Nov 25"))
    }

    @Test func currentCaregiverChangesExactlyAtPickupWhileTheOvernightStripKeepsTheRecipient() throws {
        let rules = try agreements()
        let pickup = clock("2026-11-25", hour: 9)
        func home(at instant: Date) -> HomeSnapshot {
            HomeSnapshot(now: instant, zone: day.calendar.timeZone, familyID: family, accountID: "p",
                         parents: parents, records: children + rules)
        }
        let before = home(at: pickup.addingTimeInterval(-1))
        let atPickup = home(at: pickup)
        #expect(before.currentGroups.map(\.ownerID) == ["p"])
        #expect(before.currentGroups.first?.names == ["Mary Jo", "Elijah"])
        #expect(before.weekStrips.count == 1 && before.weekStrips.first?.owners[3] == "a")
        #expect(before.previewPickups.first?.children.map(\.id) == ["c1", "c2"])
        #expect(before.previewPickups.first?.instant == pickup)
        #expect(atPickup.currentGroups.map(\.ownerID) == ["a"])
        #expect(atPickup.previewPickups.first?.instant == pickup)
        #expect(home(at: pickup.addingTimeInterval(1)).previewPickups.isEmpty)
        #expect(before.laterPickups.first?.instant == clock("2026-11-29", hour: 9))
        #expect(atPickup.laterPickups.first?.instant == clock("2026-11-29", hour: 9))
    }

    @Test func decemberPreviewShowsEverettsWednesdayPickupAndKeepsElijahsThursdayPickupInTheWeek() {
        var everett = cycle
        everett.anchor = "2026-11-30"
        everett.blocks = [.init(firstParent: false, days: 2), .init(firstParent: true, days: 3)]
        var elijah = everett
        elijah.anchor = "2026-12-01"
        let familyChildren = [record("child", "c1", ["firstName": "Everett"]), children[1]]
        let now = day.time(on: day.date("2026-12-01")!, minute: 13 * 60 + 56)
        let home = HomeSnapshot(now: now, zone: day.calendar.timeZone, familyID: family, accountID: "p",
                                parents: parents, records: familyChildren, deviceCycles: ["c1": everett, "c2": elijah])
        #expect(home.previewPickups.map(\.instant) == [clock("2026-12-02", hour: 9)])
        #expect(home.previewPickups.map(\.recipientID) == ["p"])
        #expect(home.previewPickups.first?.children.map(\.firstName) == ["Everett"])
        #expect(home.laterPickups.first?.instant == clock("2026-12-03", hour: 9))
        #expect(home.laterPickups.first?.children.map(\.firstName) == ["Elijah"])
        #expect(Set(home.previewPickups.map(\.id)).isDisjoint(with: home.laterPickups.map(\.id)))
    }

    @Test func pickupWindowSchedulesRefreshAtEntryAndRemovesThePickupOnlyAfterItsInstant() {
        let first = clock("2026-11-25", hour: 9)
        let entry = clock("2026-11-24", hour: 9)
        var second = cycle
        second.handoffMinute = 9 * 60 + 1
        func home(at instant: Date) -> HomeSnapshot {
            HomeSnapshot(now: instant, zone: day.calendar.timeZone, familyID: family, accountID: "p",
                         parents: parents, records: children, deviceCycles: ["c1": cycle, "c2": second])
        }
        let beforeEntry = home(at: entry.addingTimeInterval(-60))
        #expect(beforeEntry.previewPickups.isEmpty)
        #expect(beforeEntry.nextPickupRefresh == entry)
        let atEntry = home(at: entry)
        #expect(atEntry.previewPickups.map(\.instant) == [first])
        #expect(atEntry.nextPickupRefresh == entry.addingTimeInterval(60))
        let atPickup = home(at: first)
        #expect(atPickup.previewPickups.map(\.instant) == [first, first.addingTimeInterval(60)])
        #expect(atPickup.nextPickupRefresh > first && atPickup.nextPickupRefresh <= first.addingTimeInterval(1))
        #expect(home(at: atPickup.nextPickupRefresh).previewPickups.map(\.instant) == [first.addingTimeInterval(60)])
    }

    @Test func springForwardWindowIncludesBothPickupsWhenItSpansThreeFamilyDates() {
        var daily = cycle
        daily.anchor = "2026-03-06"
        daily.blocks = [.init(firstParent: true, days: 1), .init(firstParent: false, days: 1)]
        daily.handoffMinute = 30
        let now = day.time(on: day.date("2026-03-07")!, minute: 23 * 60 + 30)
        let sunday = day.time(on: day.date("2026-03-08")!, minute: 30)
        let monday = day.time(on: day.date("2026-03-09")!, minute: 30)
        let home = HomeSnapshot(now: now, zone: day.calendar.timeZone, familyID: family, accountID: "p",
                                parents: parents, records: children, deviceCycles: ["c1": daily])
        #expect(monday.timeIntervalSince(now) == 24 * 60 * 60)
        #expect(home.previewPickups.map(\.instant) == [sunday, monday])
        #expect(home.previewPickups.map(\.recipientID) == ["p", "a"])
        #expect(home.previewPickups.allSatisfy { $0.children.map(\.id) == ["c1"] })
    }

    @Test func pickupExactlyAtTomorrowsMidnightIsInsideTheWindowStartingAtMidnight() {
        var midnight = cycle
        midnight.handoffMinute = 0
        let home = snapshot([], date: "2026-11-24", hour: 0, device: ["c1": midnight])
        #expect(home.previewPickups.map(\.instant) == [clock("2026-11-25", hour: 0)])
    }

    @Test func fallBackWindowEndsAtElevenStandardTimeAfterStartingAtNoonDaylightTime() {
        var first = cycle
        first.anchor = "2026-10-31"
        first.blocks = [.init(firstParent: true, days: 1), .init(firstParent: false, days: 1)]
        first.handoffMinute = 11 * 60
        var second = first
        second.handoffMinute = 11 * 60 + 1
        let home = snapshot([], date: "2026-10-31", hour: 12, device: ["c1": first, "c2": second])
        let end = clock("2026-11-01", hour: 11)
        #expect(end.timeIntervalSince(clock("2026-10-31", hour: 12)) == 24 * 60 * 60)
        #expect(home.previewPickups.map(\.instant) == [end])
        #expect(home.previewPickups.first?.children.map(\.id) == ["c1"])
        #expect(home.laterPickups.first?.instant == end.addingTimeInterval(60))
    }

    @Test func onlyAnAcceptedChangeSplitsTheAffectedChildrenAndUpdatesActivity() throws {
        let rules = try agreements()
        let key = "2026-11-26"
        let timeline = CustodyTimeline(records: rules, zone: day.calendar.timeZone)
        let plan = try timeline.overnightPlan(childIDs: ["c1"], nights: [key], caregiverID: "p")
        var change = record("proposal", "change", try plan.fields())
        change.payload["status"] = "pending"
        change.payload["baseRevision"] = "2"
        change.payload["proposer"] = "p"
        change.payload["recipient"] = "a"
        for account in ["p", "a"] {
            let pending = snapshot(rules + [change], account: account, date: key)
            #expect(pending.requests.map(\.id) == ["change"])
            #expect(pending.currentGroups.map(\.ownerID) == ["a"])
            #expect(pending.weekStrips.count == 1)
            #expect(pending.activity.isEmpty)
        }
        change.payload["status"] = "approved"
        change.resolvedAt = clock("2026-11-25", hour: 14)
        for account in ["p", "a"] {
            let approved = snapshot(rules + [change], account: account, date: key)
            #expect(approved.requests.isEmpty)
            #expect(approved.currentGroups.map(\.ownerID) == ["p", "a"])
            #expect(approved.currentGroups.map(\.childIDs) == [["c1"], ["c2"]])
            #expect(approved.activity.map(\.id) == ["decided:change"])
            let nextDay = snapshot(rules + [change], account: account, date: "2026-11-27")
            #expect(nextDay.currentGroups.map(\.ownerID) == ["a"])
            #expect(nextDay.weekStrips.map { $0.children.map(\.id) } == [["c1"], ["c2"]])
            #expect(nextDay.weekStrips.map { $0.owners[4] } == ["p", "a"])
        }
    }

    @Test func joinedCaregiverAndLegacySlotShareOneHouseholdStripAndPickup() throws {
        let rules = try agreements()
        var legacy = cycle
        legacy.parentB = "co-parent"
        var joined = parents
        joined[1].roleID = "co-parent"
        // One child has an organizer-only rotation; the other has an approved family agreement.
        func home(at hour: Int) -> HomeSnapshot {
            HomeSnapshot(now: clock("2026-11-25", hour: hour), zone: day.calendar.timeZone,
                         familyID: family, accountID: "p", parents: joined, records: children + [rules[1]],
                         deviceCycles: ["c1": legacy])
        }
        let before = home(at: 8)
        #expect(before.weekStrips.count == 1 && before.weekStrips.first?.owners[3] == "a")
        #expect(before.previewPickups.map(\.recipientID) == ["a"])
        #expect(before.previewPickups.first?.children.map(\.id) == ["c1", "c2"])
        let after = home(at: 9)
        #expect(after.currentGroups.map(\.ownerID) == ["a"])
        #expect(after.currentGroups.first?.childIDs == ["c1", "c2"])
    }

    @Test func siblingsWithDifferentDepartureTimesShareTheCurrentGroupAndWeekOnly() throws {
        var rules = try agreements()
        var noon = cycle
        noon.handoffMinute = 720
        rules[1].payload["cycle"] = try noon.encoded()
        let school = record("proposal", "school", ["type": "pickup", "status": "approved", "child": "c1",
                            "start": "2026-11-25", "pickupMinute": "420", "replacement": "p", "baseRevision": "2"])
        let home = snapshot(rules + [school], date: "2026-11-24")
        #expect(home.currentGroups.map(\.ownerID) == ["p"])
        #expect(home.currentGroups.first?.childIDs == ["c1", "c2"])
        #expect(home.weekStrips.count == 1)
        #expect(home.previewPickups.map { $0.children.map(\.id) } == [["c1"], ["c2"]])
        #expect(home.previewPickups.map(\.instant) == [clock("2026-11-25", hour: 9), clock("2026-11-25", hour: 12)])
        let sameTime = snapshot(try agreements() + [school], date: "2026-11-24")
        #expect(sameTime.previewPickups.map { $0.children.map(\.id) } == [["c1", "c2"]])
    }

    @Test func simultaneousTransfersToDifferentParentsKeepSeparateRowsInBothParentViews() throws {
        var reverse = cycle
        reverse.blocks = cycle.blocks.map { .init(firstParent: !$0.firstParent, days: $0.days) }
        var rules = try agreements()
        rules[0].payload["cycle"] = try reverse.encoded()
        for account in ["p", "a"] {
            let morning = snapshot(rules, account: account, hour: 8)
            #expect(morning.previewPickups.map(\.recipientID) == ["a", "p"])
            #expect(morning.previewPickups.map { $0.children.map(\.id) } == [["c2"], ["c1"]])
            #expect(morning.previewPickups.allSatisfy { $0.instant == clock("2026-11-25", hour: 9) })
            #expect(morning.laterPickups.map { day.key($0.date) } == ["2026-11-29", "2026-11-29"])
            #expect(Set((morning.previewPickups + morning.laterPickups).map(\.id)).count == 4)
            let evening = snapshot(rules, account: account, hour: 18)
            #expect(evening.previewPickups.isEmpty)
        }
    }

    @Test func onlyAnAcceptedPickupChangeSeparatesTheCurrentCaregiversAtNine() throws {
        let records = try agreements()
        let timeline = CustodyTimeline(records: records, zone: day.calendar.timeZone)
        let transfer = try #require(timeline.handoffs(on: "2026-11-25", childIDs: ["c1", "c2"]).first)
        var atNoon = transfer.current
        atNoon.minute = 720
        var proposal = record("proposal", "delayed", try transfer.proposalFields(proposed: atNoon, children: ["c1"]))
        proposal.payload["baseRevision"] = "2"
        proposal.payload["status"] = "pending"
        #expect(snapshot(records + [proposal], hour: 9).currentGroups.map(\.ownerID) == ["a"])
        proposal.payload["status"] = "approved"
        let changed = snapshot(records + [proposal], hour: 9)
        #expect(changed.currentGroups.map(\.ownerID) == ["p", "a"])
        #expect(changed.weekStrips.count == 1)
        #expect(changed.previewPickups.map { $0.children.map(\.id) } == [["c2"], ["c1"]])
        #expect(changed.laterPickups.map { $0.children.map(\.id) } == [["c1", "c2"]])
        #expect(changed.previewPickups.map(\.instant) == [clock("2026-11-25", hour: 9), clock("2026-11-25", hour: 12)])
        #expect(changed.laterPickups.map(\.instant) == [clock("2026-11-29", hour: 9)])
        #expect(snapshot(records + [proposal], hour: 12).currentGroups.map(\.ownerID) == ["a"])
    }

    @Test func pickupsShowUnknownTimeOnlyWhenThereIsAnActualArrangement() {
        var untimed = cycle
        untimed.handoffMinute = nil
        let none = snapshot([], device: ["c1": untimed])
        #expect(none.previewPickups.isEmpty && none.laterPickups.isEmpty)
        untimed.handlingParentID = "a"
        let arranged = snapshot([], date: "2026-11-24", device: ["c1": untimed])
        #expect(arranged.laterPickups.first?.recipientID == "a")
        #expect(arranged.laterPickups.first.map { day.key($0.date) } == "2026-11-25")
        #expect(arranged.laterPickups.first?.instant == nil)
        #expect(arranged.previewPickups.isEmpty)
        let onDate = snapshot([], date: "2026-11-25", hour: 23, device: ["c1": untimed])
        #expect(onDate.previewPickups.isEmpty)
        #expect(onDate.laterPickups.first?.recipientID == "a")
        #expect(onDate.laterPickups.first?.instant == nil)
        #expect(onDate.laterPickups.first.map { day.key($0.date) } == "2026-11-25")
    }

    @Test func aLatePickupInTheRotationZoneUsesTheFollowingFamilyDate() {
        var pacific = cycle
        pacific.zoneID = "America/Los_Angeles"
        pacific.handoffMinute = 23 * 60 + 30
        let rules = ["c1": pacific, "c2": pacific]
        let expected = day.time(on: day.date("2026-11-26")!, minute: 90)
        func home(at now: Date) -> HomeSnapshot {
            HomeSnapshot(now: now, zone: day.calendar.timeZone, familyID: family, accountID: "p", parents: parents,
                         records: children, deviceCycles: rules)
        }
        let before = home(at: expected.addingTimeInterval(-1))
        #expect(before.currentGroups.map(\.ownerID) == ["p"])
        #expect(before.previewPickups.first.map { day.key($0.date) } == "2026-11-26")
        #expect(before.previewPickups.first?.instant == expected)
        let atPickup = home(at: expected)
        #expect(atPickup.currentGroups.map(\.ownerID) == ["a"])
        #expect(atPickup.previewPickups.map(\.instant) == [expected])
        let priorFamilyDate = home(at: clock("2026-11-25", hour: 23))
        #expect(priorFamilyDate.previewPickups.map(\.instant) == [expected])
        #expect(!priorFamilyDate.laterPickups.contains { $0.instant == expected })
    }

    @Test func eachChildsNextPickupCanBeMonthsAheadOrAbsent() {
        var later = cycle
        later.anchor = "2027-11-22"
        let future = snapshot([], device: ["c1": later])
        #expect(future.currentGroups.count == 1 && future.currentGroups.first?.ownerID == nil)
        #expect(future.currentGroups.first?.childIDs == ["c1", "c2"])
        #expect(future.laterPickups.first.map { day.key($0.date) } == "2027-11-25")
        #expect(future.laterPickups.first?.children.map(\.id) == ["c1"])
        #expect(future.requests.isEmpty && future.comingUp.isEmpty && future.activity.isEmpty)
    }

    @Test func comingUpExpandsRealOccurrencesAndSkipsFinishedAndUnrelatedEvents() throws {
        let closure = record("event", "break", ["category": "closure", "date": "2026-11-22", "endDate": "2026-11-25"])
        var value = CalendarEventValue(date: "2026-11-25")
        value.title = "Practice"
        value.allDay = false
        value.minute = 420
        value.endMinute = 480
        value.weekly = true
        value.childIDs = ["c1"]
        var weekly = record("event", "practice", value.payload)
        let original = try #require(EventSchedule.occurrences(on: day.date("2026-12-02")!, in: weekly, day: day).first)
        weekly = try EventSchedule.changing(original, to: nil, scope: .one)
        let second = try #require(EventSchedule.occurrences(on: day.date("2026-12-09")!, in: weekly, day: day).first)
        var moved = second.value
        moved.date = "2026-11-27"
        weekly = try EventSchedule.changing(second, to: moved, scope: .one)
        let third = try #require(EventSchedule.occurrences(on: day.date("2026-12-16")!, in: weekly, day: day).first)
        var movedAgain = third.value
        movedAgain.date = "2026-11-28"
        weekly = try EventSchedule.changing(third, to: movedAgain, scope: .one)
        let far = record("event", "spring", ["title": "School concert", "date": "2027-05-12"])
        let ended = record("event", "ended", ["title": "Breakfast", "date": "2026-11-25",
                                               "allDay": "false", "minute": "480", "endMinute": "510"])
        let excluded = record("event", "unrelated", ["date": "2026-11-26", "child": "other-child"])
        var foreign = far
        foreign.id = "foreign-concert"
        foreign.familyID = "different-family"
        foreign.payload["date"] = "2026-11-26"
        let snapshot = snapshot([far, excluded, ended, foreign, weekly, closure])
        #expect(snapshot.comingUp.map { $0.record.id } == ["break", "practice", "practice"])
        #expect(snapshot.comingUp.map(\.originalDate) == ["2026-11-22", "2026-12-09", "2026-12-16"])
        #expect(snapshot.comingUp.map { $0.value.date } == ["2026-11-22", "2026-11-27", "2026-11-28"])
        #expect(snapshot.eligibleEvents.map(\.id) == snapshot.comingUp.map(\.id))
        #expect(!snapshot.activity.contains { $0.id == "added:unrelated" })
        #expect(snapshot.activity.contains { $0.id == "added:spring" })
    }

    @Test func homeEventsCountIncludesEveryEligibleOccurrenceBeforeLimitingThePreview() {
        let closure = record("event", "closure", ["date": "2026-11-28", "endDate": "2026-12-01", "category": "closure"])
        let ended = timedEvent("breakfast", on: "2026-11-29", from: 480, until: 540)
        let justEnded = timedEvent("ends-at-noon", on: "2026-11-29", from: 690, until: 720)
        let ongoing = timedEvent("game", on: "2026-11-29", from: 660, until: 750)
        let laterToday = timedEvent("lesson", on: "2026-11-29", from: 900, until: 945)
        let daySeven = timedEvent("saturday", on: "2026-12-05", from: 1439, until: 1440)
        let dayEight = timedEvent("sunday", on: "2026-12-06", from: 0, until: 60)
        let records = [dayEight, laterToday, justEnded, daySeven, ended, closure, ongoing]

        let home = snapshot(records, date: "2026-11-29", hour: 12)
        #expect(home.comingUp.map { $0.record.id } == ["closure", "game", "lesson"])
        #expect(home.eligibleEvents.map { $0.record.id } == ["closure", "game", "lesson", "saturday"])

        let afterGame = snapshot(records, date: "2026-11-29", hour: 13)
        #expect(afterGame.comingUp.map { $0.record.id } == ["closure", "lesson", "saturday"])
        #expect(afterGame.eligibleEvents.map(\.id) == afterGame.comingUp.map(\.id))
    }

    @Test(arguments: [("2026-12-01", 900, "Tue, Dec 1", "3 PM CST"),
                      ("2026-07-01", 930, "Wed, Jul 1", "3:30 PM CDT")])
    func eventCardsUseTheOccurrenceDateForItsChicagoClockAndZone(date: String, minute: Int, heading: String, clockText: String) throws {
        var appointment = timedEvent("practice", on: date, from: minute, until: minute + 30)
        appointment.payload["title"] = "Test"
        appointment.payload["child"] = "c1"
        let home = snapshot([appointment], date: date, hour: 8)
        let occurrence = try #require(home.eligibleEvents.first)
        let summary = HomeEventSummary(occurrence: occurrence, children: home.children, day: home.day,
                                       now: clock(date, hour: 8), locale: Locale(identifier: "en_US"))
        #expect(summary.title == "Test")
        #expect(summary.audience == "For Mary Jo")
        #expect(summary.timing == heading)
        let renderedTime = summary.timingDetail?.components(separatedBy: .whitespaces).joined(separator: " ")
        #expect(renderedTime == clockText)
    }

    @Test func eventCardsDescribeExplicitChildrenAndOngoingAndFamilyWideEvents() throws {
        let visit = record("event", "visit", ["title": "New event", "date": "2026-11-30", "endDate": "2026-12-03",
                                              "allDay": "false", "minute": "900", "endMinute": "960", "childIDs": #"["c2","c1"]"#])
        let closure = record("event", "closure", ["category": "closure", "date": "2026-12-02", "endDate": "2026-12-04"])
        let home = snapshot([visit, closure], date: "2026-12-01", hour: 10)
        let now = clock("2026-12-01", hour: 10)
        let locale = Locale(identifier: "en_US")
        let ongoing = try #require(home.eligibleEvents.first)
        let details = HomeEventSummary(occurrence: ongoing, children: home.children, day: day, now: now, locale: locale)
        #expect(details.title == "New event")
        #expect(details.audience == "For Mary Jo & Elijah")
        #expect(details.timing == "Ongoing")
        #expect(details.timingDetail == "Ends Dec 3")

        let future = try #require(home.eligibleEvents.last)
        let breakDetails = HomeEventSummary(occurrence: future, children: home.children, day: day, now: now, locale: locale)
        #expect(breakDetails.title == "School break")
        #expect(breakDetails.audience == "For all children")
        #expect(breakDetails.timing == "Wed, Dec 2")
        #expect(breakDetails.timingDetail == "All day")
        let noRoster = HomeEventSummary(occurrence: future, children: [], day: day, now: now, locale: locale)
        #expect(noRoster.audience == nil)
        let onFinalDay = HomeEventSummary(occurrence: future, children: home.children, day: day,
                                          now: clock("2026-12-04", hour: 21), locale: locale)
        #expect(onFinalDay.timing == "Ongoing")
        #expect(onFinalDay.timingDetail == "Ends Dec 4")
    }

    @Test func aQuietWeekDoesNotPullInTheNextScheduledEvent() {
        let dayEight = timedEvent("day-eight", on: "2026-12-06", from: 0, until: 15)
        let far = record("event", "concert", ["date": "2027-05-12"])
        let home = snapshot([far, dayEight], date: "2026-11-29")
        #expect(home.comingUp.isEmpty)
        #expect(home.eligibleEvents.isEmpty)
    }

    @Test func familyMidnightDropsTheFinalAllDayDateAndBringsInTheNewSeventhDay() throws {
        let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let midnight = try Date("2026-11-29T08:00:00Z", strategy: .iso8601)
        let closure = record("event", "break", ["category": "closure", "date": "2026-11-25", "endDate": "2026-11-28"])
        let saturday = timedEvent("saturday", on: "2026-12-05", from: 0, until: 30)
        let records = children + [saturday, closure]
        func ids(at now: Date) -> [String] {
            HomeSnapshot(now: now, zone: zone, familyID: family, accountID: "p", parents: parents,
                         records: records).comingUp.map { $0.record.id }
        }
        #expect(ids(at: midnight.addingTimeInterval(-1)) == ["break"])
        #expect(ids(at: midnight) == ["saturday"])
    }

    @Test(arguments: [("2026-03-02", "2026-03-08", "2026-03-09"), ("2026-10-26", "2026-11-01", "2026-11-02")])
    func comingUpUsesCalendarDaysAcrossDaylightSavingChanges(first: String, seventh: String, eighth: String) {
        let lateOnSeventh = timedEvent("late", on: seventh, from: 1425, until: 1440)
        let midnightOnEighth = timedEvent("midnight", on: eighth, from: 0, until: 30)
        let home = snapshot([midnightOnEighth, lateOnSeventh], date: first, hour: 0)
        #expect(home.comingUp.map { $0.record.id } == ["late"])
        #expect(home.eligibleEvents.count == 1)
    }

    @Test func initialSharedReviewIsShownOnceAndReopeningDoesNotMultiplyDecisions() throws {
        var shared = try agreements()
        for index in shared.indices {
            shared[index].initialRotationReviewID = "shared"
            shared[index].payload["status"] = "pending"
        }
        var individual = record("proposal", "hand", ["type": "pickup", "status": "pending", "start": "2026-12-01",
                                                 "proposer": "a", "recipient": "p", "child": "c1"])
        let incoming = snapshot(shared + [individual], account: "p")
        #expect(incoming.requests.map(\.id) == ["hand", "cycle-c1"])
        #expect(snapshot(shared + [individual], account: "a").requests.map(\.id) == ["cycle-c1", "hand"])
        for index in shared.indices {
            shared[index].payload["status"] = "approved"
            shared[index].resolvedAt = clock("2026-11-24", hour: 12)
        }
        for outcome in ["declined", "withdrawn"] {
            individual.payload["status"] = outcome
            individual.resolvedAt = clock("2026-11-25", hour: 8)
            let updated = snapshot(shared + [individual])
            #expect(updated.requests.isEmpty)
            #expect(updated.activity.map(\.id) == ["decided:hand", "decided:shared"])
        }
    }
}
