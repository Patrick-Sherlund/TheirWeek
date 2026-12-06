#if DEBUG && targetEnvironment(simulator)
import Foundation

/// Translates a mock scenario supplied by the test runner into ordinary family records.
/// The JSON belongs to the test bundles. Normal app launches never install these records.
struct StayPreviewFixture: Decodable {
    struct Span: Decodable {
        let owner: String
        let start: String
        let end: String?
    }
    struct Transport: Decodable {
        let children: [String]
        let actor: String?
        let date: String
        let time: String?
        let location: String?

        var minute: Int? {
            guard let parts = time?.split(separator: ":"), parts.count == 2,
                  let hour = Int(parts[0]), let minute = Int(parts[1]) else { return nil }
            return hour * 60 + minute
        }
    }
    struct Group: Decodable {
        let children: [String]
        let owner: String
        let start: String
        let end: String
        let next: Span?
        let transports: [Transport]
    }
    struct Event: Decodable {
        let title: String
        let time: String
        let scope: String
        let startDate: String?
        let endDate: String?
        let endTime: String?
    }

    let id: String
    let groups: [Group]
    let asOf: String
    let selected: String?
    let events: [Event]?
    let zone: String?

    func records(parent: String, coparent: String, changeStatus: String? = nil,
                 makeRecord: (String, [String: String], String, UInt8, Int) -> FamilyRecord) throws -> [FamilyRecord] {
        guard let zone = TimeZone(identifier: zone ?? "America/Chicago") else { throw WeekError("Invalid test time zone.") }
        let day = FamilyDay(zone: zone)
        let names = groups.isEmpty ? ["Everett", "Elijah"] : groups.flatMap(\.children)
        var records = [FamilyRecord]()
        var ids = [String: String]()
        func caregiver(_ name: String) -> String { name == "Patrick" ? parent : coparent }
        func date(_ key: String) throws -> Date {
            guard let value = day.date(key) else { throw WeekError("Invalid test date: \(key)") }
            return value
        }
        func count(_ start: String, _ end: String) throws -> Int {
            let days = try day.calendar.dateComponents([.day], from: date(start), to: date(end))
            guard let nights = days.day, nights >= 0 else { throw WeekError("Invalid test stay.") }
            return nights + 1
        }
        func proposal(_ fields: [String: String], status: String = "approved") {
            var payload = fields
            payload["status"] = status
            payload["proposer"] = parent
            payload["recipient"] = coparent
            payload["baseRevision"] = String(records.count)
            records.append(makeRecord("proposal", payload, parent, UInt8(12 + records.count), 2))
        }
        for (index, name) in names.enumerated() {
            var child = makeRecord("child", ["firstName": name, "lastName": "Sherlund"], parent, UInt8(7 + index), 1)
            child.createdAt = Date(timeIntervalSince1970: Double(index + 1))
            records.append(child)
            ids[name] = child.id
        }
        for group in groups {
            for name in group.children {
                guard let child = ids[name] else { continue }
                let owner = caregiver(group.owner)
                let transport = group.transports.first { $0.children.contains(name) }
                func finiteStay(owner: String, start: String, end: String) {
                    proposal(["type": "exception", "child": child, "start": start, "end": end, "replacement": owner])
                }
                guard let next = group.next else {
                    finiteStay(owner: owner, start: group.start, end: group.end)
                    continue
                }
                // For the pending/accepted pair, install the same underlying 2–2–3.
                // Apply the submitted change below through the production proposal format.
                let isExtension = ["12", "13"].contains(id)
                let end = isExtension ? "2026-11-29" : group.end
                let nextStart = isExtension ? "2026-11-30" : next.start
                let followsImmediately = try day.key(day.adding(1, to: date(end))) == nextStart
                let nextOwner = caregiver(next.owner)
                if !followsImmediately || next.end == nil {
                    finiteStay(owner: owner, start: group.start, end: end)
                    if let end = next.end {
                        finiteStay(owner: nextOwner, start: nextStart, end: end)
                    } else {
                        let openCycle = CustodyCycle(pattern: .custom, anchor: nextStart,
                            zoneID: day.calendar.timeZone.identifier, parentA: parent, parentB: coparent,
                            startsWithA: nextOwner == parent, alternateChoiceA: true,
                            blocks: [.init(firstParent: nextOwner == parent, days: 1)])
                        proposal(["type": "cycle", "cycle": try openCycle.encoded(), "child": child, "start": nextStart])
                    }
                } else {
                    guard let nextEnd = next.end else { throw WeekError("Expected a dated test stay.") }
                    let first = try count(group.start, end)
                    let second = try count(nextStart, nextEnd)
                    let baseline = group.start == "2026-11-28" && first == 2 && second == 2
                    var cycle = CustodyCycle(pattern: baseline ? .twoTwoThree : .custom, anchor: group.start,
                        zoneID: day.calendar.timeZone.identifier, parentA: parent, parentB: coparent,
                        startsWithA: owner == parent, alternateChoiceA: true,
                        blocks: baseline ? [] : [.init(firstParent: owner == parent, days: first),
                                                 .init(firstParent: nextOwner == parent, days: second)],
                        startsAtFirstBlock: true)
                    if transport?.location == nil {
                        cycle.handlingParentID = transport?.actor.map(caregiver)
                        cycle.handoffMinute = transport?.minute
                    }
                    proposal(["type": "cycle", "cycle": try cycle.encoded(), "child": child, "start": group.start])
                }
                if let transport, let actor = transport.actor, let minute = transport.minute,
                   !followsImmediately || transport.location != nil {
                    proposal(["type": "pickup", "child": child, "start": transport.date, "replacement": caregiver(actor),
                              "pickupMinute": String(minute), "location": transport.location ?? ""])
                }
            }
        }
        if ["12", "13"].contains(id) {
            let children = names.compactMap { ids[$0] }
            let timeline = CustodyTimeline(records: records, zone: day.calendar.timeZone)
            if let agreed = timeline.handoffs(on: "2026-11-30", childIDs: children).first {
                var moved = agreed.current
                moved.date = "2026-12-01"
                let nights = children.map { HandoffOvernightChange(childID: $0, date: "2026-11-30", current: coparent, proposed: parent) }
                let fields = try agreed.proposalFields(proposed: moved, children: children, overnightChanges: nights)
                proposal(fields, status: changeStatus ?? (id == "12" ? "pending" : "approved"))
            }
        }
        func clockMinute(_ time: String) throws -> Int {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = day.calendar.timeZone
            formatter.dateFormat = "h:mm a"
            guard let instant = formatter.date(from: time) else { throw WeekError("Invalid test event time.") }
            let clock = day.calendar.dateComponents([.hour, .minute], from: instant)
            guard let hour = clock.hour, let minute = clock.minute else { throw WeekError("Invalid test clock.") }
            return hour * 60 + minute
        }
        for event in events ?? [] {
            var value = CalendarEventValue(date: event.startDate ?? selected ?? asOf)
            value.title = event.title
            value.allDay = false
            value.minute = try clockMinute(event.time)
            value.endDate = event.endDate
            value.endMinute = try event.endTime.map(clockMinute) ?? value.minute + 60
            value.childIDs = ids[event.scope].map { [$0] }
            records.append(makeRecord("event", value.payload, parent, UInt8(40 + records.count), 1))
        }
        return records
    }
}
#endif
