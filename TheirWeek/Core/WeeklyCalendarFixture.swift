#if DEBUG && targetEnvironment(simulator)
import Foundation

extension AppStore {
    /// Seeds ordinary calendar records in an isolated UI-test family. Proposals go
    /// through the same timeline calculation and approval flow used by the editor.
    func installWeeklyCalendarFixture(
        parent: FamilyMember, coparent: FamilyMember,
        makeRecord: (String, [String: String], String, UInt8, Int) -> FamilyRecord
    ) {
        if let json = ProcessInfo.processInfo.environment["TW_TEST_STAY_PREVIEW"] {
            if let fixture = try? JSONDecoder().decode(StayPreviewFixture.self, from: Data(json.utf8)),
               let seeded = try? fixture.records(parent: parent.id, coparent: coparent.id, makeRecord: makeRecord) {
                records += seeded
            }
            return
        }
        if let homeCase = ProcessInfo.processInfo.environment["TW_TEST_HOME_CASE"] {
            installHomeFixture(homeCase, parent: parent, coparent: coparent, makeRecord: makeRecord)
            return
        }
        let scenario = ProcessInfo.processInfo.environment["TW_TEST_WEEK_CASE"]
        let dayDetails = scenario == "day-details" || scenario == "day-details-split"
        let agendaFixture = scenario?.hasPrefix("agenda-") == true
        let namesakes = scenario == "duplicate-given-names"
        let split = scenario == "split" || namesakes
        let pending = scenario == "pending" || scenario == "pending-single"
        var children = [String]()
        let profiles = namesakes ? [("Mary Ann", "Adams"), ("Mary Ann", "Brown")] :
            [("Everett", "Sherlund"), ("Elijah", "Sherlund")]
        for (index, profile) in profiles.enumerated() {
            let (given, surname) = profile
            var child = makeRecord("child", ["firstName": given, "lastName": surname, "name": given + " " + surname],
                                   parent.id, UInt8(7 + index), 1)
            child.createdAt = Date(timeIntervalSince1970: Double(index))
            records.append(child)
            children.append(child.id)
            if scenario == "unassigned" { continue }
            var cycle: CustodyCycle
            if dayDetails || agendaFixture {
                cycle = CustodyCycle(pattern: scenario == "day-details-split" && index == 1 ? .weekly : .twoTwoThree,
                                     anchor: "2026-11-28", zoneID: familyZone.identifier,
                                     parentA: parent.id, parentB: coparent.id, startsWithA: true,
                                     alternateChoiceA: true, blocks: [], startsAtFirstBlock: true)
            } else {
                let firstStay = split && index == 0 ? 4 : 3
                cycle = CustodyCycle(pattern: .custom, anchor: "2026-11-22", zoneID: familyZone.identifier,
                                     parentA: parent.id, parentB: scenario == "unnamed-co-parent" ? "co-parent" : coparent.id, startsWithA: true,
                                     alternateChoiceA: true, blocks: [.init(firstParent: true, days: firstStay),
                                                                     .init(firstParent: false, days: 7 - firstStay)],
                                     handoffMinute: 480, startsAtFirstBlock: true)
                cycle.handoffLocation = "Patrick’s home"
            }
            if agendaFixture, ProcessInfo.processInfo.environment["TW_TEST_STAY_VIA_HANDOFF"] == "1" {
                cycle.handoffMinute = 540
            }
            if scenario == "simultaneous" {
                cycle.handoffMinute = nil
                cycle.handlingParentID = coparent.id
            }
            func addCycle(_ cycle: CustodyCycle, start: String, id: UInt8) {
                guard let encoded = try? cycle.encoded() else { return }
                let fields = ["type": "cycle", "status": "approved", "child": child.id,
                              "start": start, "cycle": encoded, "proposer": parent.id, "baseRevision": String(approvedRevision)]
                records.append(makeRecord("proposal", fields, parent.id, id, 2))
            }
            addCycle(cycle, start: cycle.anchor, id: UInt8(12 + index))
            if pending {
                // Thursday's agreed transfer location differs from Friday's.
                cycle.handoffLocation = "Alexis’s home"
                addCycle(cycle, start: "2026-11-26", id: UInt8(14 + index))
                cycle.handoffLocation = "Patrick’s home"
                addCycle(cycle, start: "2026-11-27", id: UInt8(16 + index))
            }
        }
        func addEvent(_ id: UInt8, _ title: String, date: String, children: [String], category: String,
                      minute: Int? = nil, endMinute: Int? = nil, end: String? = nil, location: String? = nil,
                      adult: String? = nil, weekly: Bool = false) {
            var event = CalendarEventValue(date: date)
            event.title = title
            event.category = category
            event.allDay = minute == nil
            event.endDate = end
            event.weekly = weekly
            event.childIDs = children
            event.location = location
            event.responsibleAdultID = adult
            if let minute {
                event.minute = minute
                event.endMinute = endMinute ?? minute + 60
            }
            records.append(makeRecord("event", event.payload, parent.id, id, 1))
        }
        if agendaFixture {
            if scenario == "agenda-mixed" || scenario == "agenda-continuous" {
                addEvent(31, scenario == "agenda-mixed" ? "Family visit" : "New event",
                         date: "2026-11-30", children: children, category: "other", minute: 900,
                         endMinute: 960, end: "2026-12-03")
            }
            if scenario == "agenda-mixed" || scenario == "agenda-individual" {
                if scenario == "agenda-individual" {
                    addEvent(32, "Haircut", date: "2026-11-30", children: [children[1]], category: "other",
                             minute: 960, endMinute: 990)
                }
                addEvent(33, "Dentist appointment", date: "2026-12-01", children: [children[1]], category: "other",
                         minute: 540, endMinute: 585)
                addEvent(34, "Karate practice", date: "2026-12-01", children: [children[0]], category: "other",
                         minute: 1050, endMinute: 1110)
                addEvent(35, "Library visit", date: "2026-12-02", children: children, category: "other")
                addEvent(36, "School concert", date: "2026-12-03", children: children, category: "school",
                         minute: 1080, endMinute: 1155)
                addEvent(37, "Piano lesson", date: "2026-12-04", children: [children[1]], category: "other",
                         minute: 960, endMinute: 1005)
            }
            if scenario == "agenda-weekdays" {
                for (index, day) in ["2026-11-23", "2026-11-24", "2026-11-25", "2026-11-26", "2026-11-27"].enumerated() {
                    addEvent(UInt8(40 + index), "After-school practice", date: day, children: [children[0]],
                             category: "school", minute: 900, endMinute: 960, weekly: true)
                }
            }
            if scenario == "agenda-long" {
                addEvent(45, "After-school rehearsal and costume fitting for the winter concert", date: "2026-12-01",
                         children: [children[0]], category: "school", minute: 1050, endMinute: 1110)
            }
            return
        }
        if dayDetails {
            addEvent(22, "School closed", date: "2028-01-31", children: children, category: "closure", end: "2028-02-02")
            addEvent(23, "Piano lesson", date: "2028-02-01", children: [children[0]], category: "other", minute: 16 * 60)
            for (index, name) in ["Breakfast club", "Assembly", "Field trip", "Lunch", "Parent conference",
                                  "Library visit", "Swim lesson", "Family dinner"].enumerated() {
                addEvent(UInt8(30 + index), name, date: "2028-02-07", children: children,
                         category: "other", minute: (8 + index) * 60)
            }
            return
        }
        addEvent(22, "School break", date: "2026-11-25", children: scenario == "scoped-closure" ? [children[1]] : children,
                 category: "closure", end: "2026-11-27")
        addEvent(23, "Swim lesson", date: "2026-11-24", children: [children[0]], category: "other",
                 minute: 960, location: "Aquatic Center", adult: parent.id)
        addEvent(24, "Piano lesson", date: "2026-11-25", children: [children[1]], category: "other",
                 minute: 930, location: "Music studio")
        if split || scenario == "simultaneous" {
            addEvent(25, "Art class", date: "2026-11-25", children: [children[0]], category: "other",
                     minute: scenario == "simultaneous" ? 930 : 780, location: "Community center")
        }
        if scenario == "spring-clock" {
            addEvent(30, "Early train", date: "2027-03-14", children: children, category: "other",
                     minute: 105, endMinute: 195, location: "Union Station")
        }
        if scenario == "travel" {
            addEvent(27, "Train trip", date: "2026-11-25", children: children, category: "other",
                     minute: 21 * 60, endMinute: 390, end: "2026-11-26", location: "Union Station")
            addEvent(28, "School trip", date: "2026-11-26", children: [children[0]], category: "school",
                     end: "2026-11-28")
            addEvent(29, "Winter break", date: "2026-12-23", children: children, category: "closure",
                     end: "2027-01-04")
        }
        if pending {
            let ids = scenario == "pending-single" ? [children[0]] : children
            let timeline = CustodyTimeline(records: records, zone: familyZone)
            guard let plan = try? timeline.overnightPlan(childIDs: ids, nights: ["2026-11-26"], caregiverID: parent.id),
                  var fields = try? plan.fields() else { return }
            fields["proposer"] = parent.id
            fields["recipient"] = coparent.id
            fields["status"] = "pending"
            fields["baseRevision"] = String(approvedRevision)
            fields["submittedAt"] = "2026-11-24T18:00:00Z"
            records.append(makeRecord("proposal", fields, parent.id, 26, 1))
        }
    }
}
#endif
