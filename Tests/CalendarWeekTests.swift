import Foundation
import Testing
@testable import TheirWeek

struct CalendarWeekTests {
    let day = FamilyDay(zone: TimeZone(identifier: "America/Chicago")!)
    let kids = ["Everett", "Elijah"]
    let locale = Locale(identifier: "en_US")


    private func roster(_ ids: [String]) -> [CustodySetupChild] {
        ids.map { name in
            var record = FamilyRecord(kind: "child", payload: ["firstName": name])
            record.id = name
            return CustodySetupChild(record)
        }
    }

    private func week(_ key: String, records: [FamilyRecord], family: [String]? = nil, selected: [String]? = nil,
                      device: [String: CustodyCycle] = [:], includesAgenda: Bool = true) -> CalendarWeek {
        let children = roster(family ?? kids)
        return CalendarWeek(containing: day.date(key)!, day: day, children: children.filter { selected?.contains($0.id) != false },
                            familyChildren: children, records: records, filter: "All",
                            timeline: CustodyTimeline(records: records, zone: day.calendar.timeZone), deviceCycles: device,
                            includesAgenda: includesAgenda)
    }

    @Test(arguments: [("2026-11-29", "Nov 29–Dec 5", "2026"), ("2026-12-20", "Dec 20–26", "2026"),
                      ("2026-12-27", "Dec 27–Jan 2", "2026–2027"), ("2027-01-03", "Jan 3–9", "2027")])
    func compactHeadingSeparatesDatesAndYears(key: String, dates: String, years: String) {
        let heading = week(key, records: []).heading(in: Locale(identifier: "en_US"))
        #expect(heading.dates == dates)
        #expect(heading.years == years)
    }

    @Test func headingUsesTheAppLocaleAndFamilyZoneForBothEndpoints() throws {
        let family = FamilyDay(zone: try #require(TimeZone(identifier: "Pacific/Kiritimati")))
        // Midnight Sunday in this family's calendar is still Saturday in UTC.
        let sunday = try #require(family.date("2026-12-27"))
        let week = CalendarWeek(containing: sunday, day: family, children: [], familyChildren: [], records: [], filter: "All",
                                timeline: CustodyTimeline(records: [], zone: family.calendar.timeZone), deviceCycles: [:])
        let heading = week.heading(in: Locale(identifier: "en_GB"))
        #expect(heading.dates == "27 Dec–2 Jan")
        #expect(heading.years == "2026–2027")
        #expect(heading.accessibilityLabel == "Sunday, 27 December 2026 – Saturday, 2 January 2027")
    }

    @Test(arguments: [(["Everett"], "2026-12-15"), (["Elijah"], "2026-12-16"),
                      (["Everett", "Elijah"], "2026-12-16")])
    func weekUsesMonthsCurrentCivilDateForTheActiveChildren(childIDs: [String], expected: String) throws {
        var cycle = rotation()
        cycle.zoneID = "America/Los_Angeles"
        let devices = ["Everett": cycle]
        let now = day.time(on: try #require(day.date("2026-12-16")), minute: 30)
        let monthCalendar = day.custodyDisplayCalendar(for: childIDs) { devices[$0] }
        #expect(monthCalendar.key(now) == expected)
        #expect(day.key(day.dateMatching(now, in: monthCalendar)) == expected)
    }

    private func rotation(firstNights: Int = 3, minute: Int? = 540) -> CustodyCycle {
        CustodyCycle(pattern: .custom, anchor: "2026-11-22", zoneID: day.calendar.timeZone.identifier,
                     parentA: "Patrick", parentB: "Alexis", startsWithA: true, alternateChoiceA: false,
                     blocks: [.init(firstParent: true, days: firstNights), .init(firstParent: false, days: 4)],
                     handoffMinute: minute)
    }

    private func agreements(_ cycle: CustodyCycle, for ids: [String]) throws -> [FamilyRecord] {
        try ids.map { child in
            FamilyRecord(kind: "proposal", payload: ["type": "cycle", "status": "approved", "child": child,
                "start": cycle.anchor, "cycle": try cycle.encoded(), "baseRevision": "1"])
        }
    }

    private func event(_ title: String, on key: String, end: String? = nil, children: [String]? = nil,
                       minutes: (Int, Int)? = nil, category: String = "school") -> FamilyRecord {
        var value = CalendarEventValue(date: key)
        value.title = title
        value.childIDs = children
        value.endDate = end
        value.category = category
        if let minutes {
            value.allDay = false
            value.minute = minutes.0
            value.endMinute = minutes.1
        }
        return FamilyRecord(kind: "event", payload: value.payload)
    }

    private func events(_ date: CalendarWeek.Day) -> [CalendarOccurrence] {
        date.items.compactMap { if case .event(let event) = $0 { event } else { nil } }
    }
    private func metadata(in projection: CalendarWeek, on index: Int) -> [String] {
        let date = projection.days[index]
        return events(date).map {
            projection.eventMetadata($0, on: date.date, locale: locale)
                .replacingOccurrences(of: "\u{202F}", with: " ")
                .replacingOccurrences(of: "\u{00A0}", with: " ")
        }
    }

    private func handoffs(_ date: CalendarWeek.Day) -> [ScheduledHandoff] {
        date.items.compactMap { if case .handoff(let handoff) = $0 { handoff } else { nil } }
    }

    @Test func stayWeekPreservesFilteredAssignmentsWithoutCalendarActivities() throws {
        let key = "2026-11-25"
        let family = kids + ["Riley"]
        let device = ["Elijah": rotation(firstNights: 5)]
        let agreements = try agreements(rotation(), for: ["Everett"])
        let timeline = CustodyTimeline(records: agreements, zone: day.calendar.timeZone)
        let plan = try timeline.overnightPlan(childIDs: ["Everett"], nights: [key], caregiverID: "Patrick")
        var pending = FamilyRecord(kind: "proposal", payload: try plan.fields())
        pending.payload["status"] = "pending"
        let records = agreements + [pending, event("School trip", on: key)]
        for selected in [family, ["Everett"], ["Elijah"], ["Riley"]] {
            let calendar = week(key, records: records, family: family, selected: selected, device: device)
            let stay = week(key, records: records, family: family, selected: selected, device: device, includesAgenda: false)
            #expect(stay.days.map(\.key) == calendar.days.map(\.key))
            #expect(stay.days.count == 7)
            #expect(stay.days.allSatisfy { $0.items.isEmpty })
            for (s, c) in zip(stay.days, calendar.days) {
                #expect(s.nights.map(\.childID) == c.nights.map(\.childID))
                #expect(s.nights.map(\.custody.overnightOwner) == c.nights.map(\.custody.overnightOwner))
            }
            if selected == family {
                #expect(stay.days[3].nights.map(\.custody.overnightOwner) == ["Alexis", "Patrick", nil])
                #expect(calendar.days[3].hasEvents)
                #expect(!handoffs(calendar.days[3]).isEmpty)
            }
        }
    }

    @Test func selectingOneChildRemovesSiblingOnlyItemsAndKeepsTheSharedTransfer() throws {
        let records = try agreements(rotation(), for: kids) + [
            event("School break", on: "2026-11-25", end: "2026-11-27", children: ["Elijah"], category: "closure"),
            event("Piano lesson", on: "2026-11-25", children: ["Elijah"], minutes: (930, 960))
        ]
        let both = week("2026-11-25", records: records)
        #expect(both.days[3].owners.map(\.ownerID) == ["Alexis"])
        #expect(both.days[3].hasEvents)
        #expect(handoffs(both.days[3]).map(\.childIDs) == [kids])
        #expect(both.days.filter(\.hasEvents).map(\.key) == ["2026-11-25", "2026-11-26", "2026-11-27"])
        #expect(metadata(in: both, on: 3) == ["All day · Elijah", "3:30–4 PM · Elijah"])

        let filtered = week("2026-11-25", records: records, selected: ["Everett"])
        #expect(filtered.days.filter(\.hasEvents).isEmpty)
        let handoff = try #require(handoffs(filtered.days[3]).first)
        #expect(handoff.childIDs == ["Everett"] && handoff.current.actorID == "Alexis")
        #expect(filtered.childLabel(for: handoff.childIDs) == "Everett")
    }

    @Test func pendingThenApprovedOvernightChangesOnlyTheAgreedChildAndDateInMonthAndWeek() throws {
        let records = try agreements(rotation(), for: kids)
        let confirmed = CustodyTimeline(records: records, zone: day.calendar.timeZone)
        let key = "2026-11-26"
        let plan = try confirmed.overnightPlan(childIDs: ["Everett"], nights: [key], caregiverID: "Patrick")
        var change = FamilyRecord(kind: "proposal", payload: try plan.fields())
        change.payload["status"] = "pending"
        change.payload["baseRevision"] = "2"
        let before = week(key, records: records), pending = week(key, records: records + [change])
        #expect(pending.days.map { $0.items.map(\.id) } == before.days.map { $0.items.map(\.id) })
        #expect(before.days.map { $0.nights.map(\.custody.overnightOwner) } == pending.days.map { $0.nights.map(\.custody.overnightOwner) })

        for status in ["declined", "withdrawn", "approved"] {
            change.payload["status"] = status
            let updatedRecords = records + [change]
            let updated = week(key, records: updatedRecords)
            let timeline = CustodyTimeline(records: updatedRecords, zone: day.calendar.timeZone)
            let month = CalendarMonth(containing: day.date(key)!, day: day, children: roster(kids), records: updatedRecords,
                                      filter: "All") { child, date in timeline.monthCustody(on: day.key(date), child: child) }
            let monthDates = Dictionary(uniqueKeysWithValues: month.weeks.flatMap(\.days).compactMap { $0 }.map { ($0.key, $0) })
            for (index, date) in updated.days.enumerated() {
                let expected = index == 4 && status == "approved" ? ["Patrick", "Alexis"] : before.days[index].nights.compactMap(\.custody.overnightOwner)
                #expect(date.nights.compactMap(\.custody.overnightOwner) == expected)
                #expect(monthDates[date.key]?.nights.compactMap(\.custody.overnightOwner) == expected)
            }
            if status == "approved" {
                #expect(handoffs(updated.days[4]).map(\.current.actorID) == ["Patrick"])
                #expect(handoffs(updated.days[5]).map(\.current.actorID) == ["Alexis"])
                #expect(handoffs(updated.days[4]).map(\.childIDs) == [["Everett"]])
            }
        }
    }

    @Test func overlappingAllDayOccurrencesShowOnceOnEveryCoveredDateIncludingTheFinalDay() throws {
        let first = event("Winter break", on: "2026-12-23", end: "2027-01-04", category: "closure")
        let second = event("School trip", on: "2026-12-31", end: "2027-01-02", children: ["Everett"])
        let crossYear = week("2027-01-01", records: [first, second])
        #expect(day.key(crossYear.start) == "2026-12-27" && day.key(crossYear.end) == "2027-01-02")
        #expect(crossYear.days.map { events($0).map(\.record.id) } ==
                Array(repeating: [first.id], count: 4) + Array(repeating: [first.id, second.id], count: 3))
        #expect(crossYear.days.map(\.hasEvents) == Array(repeating: true, count: 7))
        let endWeek = week("2027-01-04", records: [first, second])
        #expect(endWeek.days.map { events($0).count } == [1, 1, 0, 0, 0, 0, 0])
        #expect(events(endWeek.days[1]).first?.id == events(crossYear.days[0]).first?.id)
    }

    @Test func tripArrivalKeepsItsOccurrenceAndPrecedesAppointmentsThatStartThatDay() throws {
        let train = event("Train trip", on: "2026-11-25", end: "2026-11-26", minutes: (21*60, 6*60+30))
        let breakfast = event("Breakfast", on: "2026-11-26", minutes: (5*60, 6*60))
        let projection = week("2026-11-25", records: [train, breakfast])
        let departure = try #require(events(projection.days[3]).first)
        let arrival = try #require(events(projection.days[4]).first)
        #expect(departure.id == arrival.id && arrival.record.id == train.id)
        #expect(events(projection.days[4]).map(\.record.id) == [train.id, breakfast.id])
        #expect(metadata(in: projection, on: 3) == ["Starts 9 PM · Through Thu, Nov 26"])
        #expect(metadata(in: projection, on: 4) == ["Ends 6:30 AM", "5–6 AM"])
        #expect(events(projection.days[5]).isEmpty)
    }

    @Test func springClockChangeUsesElapsedTimeAndAnEightAMHandoffStaysAtEight() throws {
        let key = "2027-03-14"
        let trip = event("Early trip", on: key, minutes: (105, 195))
        let pickup = FamilyRecord(kind: "proposal", payload: ["type": "pickup", "status": "approved", "child": "Everett",
            "start": key, "pickupMinute": "480", "replacement": "Patrick"])
        let projection = week(key, records: [trip, pickup])
        let entry = try #require(events(projection.days[0]).first)
        let start = day.eventTime(on: projection.start, minute: 105)
        #expect(entry.value.endingInstant(starting: projection.start, day: day).timeIntervalSince(start) == 30*60)
        #expect(metadata(in: projection, on: 0) == ["1:45–3:15 AM"])
        let instant = try #require(handoffs(projection.days[0]).first?.scheduledInstant)
        #expect(day.calendar.component(.hour, from: instant) == 8)
        #expect(projection.days.count == 7 && day.key(projection.end) == "2027-03-20")
    }

    @Test func appointmentSpanningTheRepeatedHourIdentifiesBothOffsets() throws {
        let item = event("Morning lesson", on: "2026-11-01", minutes: (90, 135))
        let projection = week("2026-11-01", records: [item])
        #expect(metadata(in: projection, on: 0) == ["1:30 AM CDT–2:15 AM CST"])
        let occurrence = try #require(events(projection.days[0]).first)
        let british = projection.eventMetadata(occurrence, on: projection.start, locale: Locale(identifier: "en_GB"))
        #expect(british == "01:30 GMT-5–02:15 GMT-6")
    }

    @Test func childScopeUsesTheVisibleSubsetAndTheAppLocale() throws {
        let item = event("Practice", on: "2026-12-01", children: kids, minutes: (960, 1020))
        let projection = week("2026-12-01", records: [item], family: kids + ["Riley"])
        let occurrence = try #require(events(projection.days[2]).first)
        let spanish = projection.eventMetadata(occurrence, on: projection.days[2].date, locale: Locale(identifier: "es_ES"))
        #expect(spanish.contains("16:00") && spanish.contains("17:00") && spanish.hasSuffix("Everett y Elijah"))
    }

    @Test func mixedDayKeepsOngoingAndAllDayEventsAboveTheTimedAppointments() {
        let visit = event("Family visit", on: "2026-11-30", end: "2026-12-03", minutes: (900, 960))
        let dentist = event("Dentist appointment", on: "2026-12-01", children: ["Elijah"], minutes: (540, 585))
        let karate = event("Karate practice", on: "2026-12-01", children: ["Everett"], minutes: (1050, 1110))
        let library = event("Library visit", on: "2026-12-02", children: kids)
        let records = [karate, dentist, library, visit]

        let projection = week("2026-12-01", records: records)
        #expect(metadata(in: projection, on: 1) == ["Starts 3 PM · Through Thu, Dec 3"])
        #expect(events(projection.days[2]).map(\.record.id) == [visit.id, dentist.id, karate.id])
        #expect(metadata(in: projection, on: 2) == [
            "Continues through Thu, Dec 3", "9–9:45 AM · Elijah", "5:30–6:30 PM · Everett"
        ])
        #expect(metadata(in: projection, on: 3) == ["Continues through Thu, Dec 3", "All day"])
        #expect(metadata(in: projection, on: 4) == ["Ends 4 PM"])
        #expect(projection.days.map(\.hasEvents) == [false, true, true, true, true, false, false])
        let one = week("2026-12-01", records: records, selected: ["Everett"])
        #expect(metadata(in: one, on: 2) == ["Continues through Thu, Dec 3", "5:30–6:30 PM"])
        #expect(metadata(in: one, on: 3) == ["Continues through Thu, Dec 3", "All day"])
    }

    @Test func sameTitleRecurringPracticesKeepDistinctSeriesAndOccurrenceIDs() {
        let dates = ["2026-11-23", "2026-11-24", "2026-11-25", "2026-11-26", "2026-11-27"]
        let practices = dates.map { date in
            var record = event("After-school practice", on: date, children: ["Everett"], minutes: (900, 960))
            record.payload["repeat"] = "weekly"
            return record
        }
        let other = event("After-school practice", on: "2026-12-01", children: ["Elijah"], minutes: (900, 960))
        let records = [other] + practices.reversed()
        let projection = week("2026-12-01", records: records)
        let following = week("2026-12-08", records: records)
        #expect(projection.days.map { events($0).count } == [0, 1, 2, 1, 1, 1, 0])
        let tuesday = events(projection.days[2])
        #expect(tuesday.map(\.record.id) == [other.id, practices[1].id].sorted())
        for offset in 1...5 {
            let current = events(projection.days[offset]).first { $0.record.id == practices[offset - 1].id }
            let next = events(following.days[offset]).first
            #expect(current?.originalDate == projection.days[offset].key)
            #expect(next?.originalDate == following.days[offset].key)
            #expect(current?.record.id == next?.record.id && current?.id != next?.id)
        }
    }

    @Test func continuousTimedEventStopsBeforeMidnightAndUsesYearAtRollover() throws {
        let visit = event("Visit", on: "2026-12-31", end: "2027-01-03", minutes: (900, 0))
        let lesson = event("Lesson", on: "2027-01-02", minutes: (1380, 1440))
        let projection = week("2026-12-31", records: [visit, lesson])
        #expect(metadata(in: projection, on: 4) == ["Starts 3 PM · Through Sat, Jan 2, 2027"])
        #expect(metadata(in: projection, on: 5) == ["Continues through Sat, Jan 2"])
        #expect(metadata(in: projection, on: 6) == ["Ends 12 AM", "11 PM–12 AM"])
        #expect(week("2027-01-03", records: [visit, lesson]).days.allSatisfy { !$0.hasEvents })
        let occurrence = try #require(events(projection.days[6]).first)
        let british = projection.eventMetadata(occurrence, on: projection.days[6].date, locale: Locale(identifier: "en_GB"))
        #expect(british == "Ends 00:00")
    }

    @Test func allDayEventsIncludeTheirFinalLocalDateAfterAMidnightClockChange() throws {
        let chile = FamilyDay(zone: try #require(TimeZone(identifier: "America/Santiago")))
        let sunday = try #require(chile.date("2026-09-06"))
        #expect(chile.calendar.component(.hour, from: sunday) == 1)
        let records = [event("Closure", on: "2026-09-05", end: "2026-09-07"),
                       event("Trip", on: "2026-09-06", end: "2026-09-07")]
        let projection = CalendarWeek(containing: sunday, day: chile, children: roster(kids), familyChildren: roster(kids),
                                      records: records, filter: "All", timeline: CustodyTimeline(records: records, zone: chile.calendar.timeZone),
                                      deviceCycles: [:])
        #expect(projection.days.map { events($0).count } == [2, 2, 0, 0, 0, 0, 0])
        #expect(chile.calendar.component(.hour, from: projection.days[1].date) == 0)
        let month = CalendarMonth(containing: sunday, day: chile, children: roster(kids), records: records, filter: "All") { _, _ in DayCustody() }
        let monthDays = month.weeks.flatMap(\.days).compactMap { $0 }
        for date in projection.days {
            let cell = try #require(monthDays.first { $0.key == date.key })
            #expect(Set(cell.events.map(\.id)) == Set(events(date).map(\.id)))
        }
    }

    @Test func fiveChildrenGroupByConfirmedNightAndDeviceUntimedDropoffFollowsTimedEvents() throws {
        let names = ["Everett", "Jordon", "Julio", "Elijah", "Riley"]
        var longer = rotation(firstNights: 5), shorter = rotation(firstNights: 3, minute: nil)
        longer.handlingParentID = "Patrick"
        shorter.handlingParentID = "Patrick"
        let cycles = Dictionary(uniqueKeysWithValues: names.enumerated().map { ($1, $0 < 3 ? longer : shorter) })
        let timed = event("Swim", on: "2026-11-25", children: ["Everett"], minutes: (930, 990))
        let projection = week("2026-11-25", records: [timed], family: names, device: cycles)
        let wednesday = projection.days[3]
        #expect(wednesday.owners.map(\.ownerID) == ["Patrick", "Alexis"])
        #expect(wednesday.owners.map(\.names) == [Array(names.prefix(3)), Array(names.suffix(2))])
        let transfer = try #require(handoffs(wednesday).first)
        #expect(transfer.childIDs == Array(names.suffix(2)) && transfer.current.minute == nil && transfer.direction == .dropoff)
        #expect(wednesday.items.last?.id == CalendarWeek.Item.handoff(transfer).id)
        let unassigned = week("2026-11-25", records: [timed], family: names)
        #expect(unassigned.days[3].owners.count == 1 && unassigned.days[3].owners[0].ownerID == nil)
        #expect(unassigned.days[3].hasEvents && handoffs(unassigned.days[3]).isEmpty)
    }
}
