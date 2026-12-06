#if DEBUG && targetEnvironment(simulator)
import Foundation
import Testing
@testable import TheirWeek

struct StayPreviewTests {
    private final class BundleToken {}
    private static func fixture(_ id: String) throws -> StayPreviewFixture {
        let url = try #require(Bundle(for: BundleToken.self).url(forResource: "StayPreviewScenarios", withExtension: "json"))
        let cases = try JSONDecoder().decode([StayPreviewFixture].self, from: Data(contentsOf: url))
        return try #require(cases.first { $0.id == id })
    }

    private func records(_ fixture: StayPreviewFixture, status: String? = nil) throws -> [FamilyRecord] {
        try fixture.records(parent: "p", coparent: "a", changeStatus: status) { kind, fields, author, serial, revision in
            var record = FamilyRecord(kind: kind, payload: fields)
            record.familyID = "stay-preview"
            record.id = "record-\(serial)"
            record.author = author
            record.revision = revision
            return record
        }
    }

    private func caregiver(_ id: String) -> String { id == "p" ? "Patrick" : id == "a" ? "Alexis" : id }

    @Test("Stay details match the supplied family scenarios", arguments: (1...19).map { String(format: "%02d", $0) })
    func scenario(_ id: String) throws {
        let fixture = try Self.fixture(id)
        let day = FamilyDay(zone: TimeZone(identifier: fixture.zone ?? "America/Chicago")!)
        let data = try records(fixture)
        let children = data.filter { $0.kind == "child" }.map(CustodySetupChild.init)
        let viewed = fixture.selected ?? fixture.asOf
        let date = try #require(day.date(viewed))
        let now = day.time(on: try #require(day.date(fixture.asOf)), minute: 12 * 60)
        let timeline = CustodyTimeline(records: data, zone: day.calendar.timeZone)
        let previews = timeline.stayPreviews(on: viewed, children: children, deviceCycle: { _ in nil })
        #expect(previews.count == fixture.groups.count)
        for expected in fixture.groups {
            let preview = try #require(previews.first { Set($0.current.children.map(\.firstName)) == Set(expected.children) })
            let current = preview.current.stay
            #expect(caregiver(current.parentID) == expected.owner)
            #expect(day.key(current.start) == expected.start)
            #expect(current.end.map(day.key) == expected.end)
            #expect(preview.next.map { caregiver($0.parentID) } == expected.next?.owner)
            #expect(preview.next.map { day.key($0.start) } == expected.next?.start)
            #expect(preview.next?.end.map(day.key) == expected.next?.end)

            let calendar = CalendarMonth(stay: preview.current, following: preview.next, viewedOn: date)
            let days = calendar.weeks.flatMap { $0.days.compactMap { $0 } }
            let visible = Dictionary(uniqueKeysWithValues: days.map { ($0.key, $0) })
            #expect(visible[viewed] != nil)
            #expect(visible[expected.start] != nil)
            #expect(visible[expected.end] != nil)
            if let next = expected.next {
                #expect(visible[next.start] != nil)
                #expect(visible[next.end ?? next.start] != nil)
            }
            for cell in days {
                var expectedOwner: String?
                if (expected.start...expected.end).contains(cell.key) { expectedOwner = expected.owner }
                if let next = expected.next, (next.start...(next.end ?? next.start)).contains(cell.key) { expectedOwner = next.owner }
                #expect(cell.overnightOwner.map(caregiver) == expectedOwner, "\(id), \(cell.key)")
            }

            let lines = preview.transportation.map { line in
                let scoped = preview.current.children.filter { line.childIDs.contains($0.id) }.map(\.firstName)
                let names = scoped.count == expected.children.count ? nil : scoped.joined(separator: " and ")
                return line.text(day: day, now: now, locale: Locale(identifier: "en_US"),
                                 children: names, name: caregiver)
                    .replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
            }
            let copy = lines.joined(separator: "\n")
            for transport in expected.transports {
                if let actor = transport.actor { #expect(copy.contains(actor)) }
                if let minute = transport.minute {
                    let clock = day.time(on: day.date(transport.date)!, minute: minute)
                    let text = day.format(clock, style: .dateTime.hour().minute().locale(Locale(identifier: "en_US")))
                        .replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
                    #expect(copy.contains(text), "\(id): \(copy)")
                }
                if let location = transport.location { #expect(copy.contains(location)) }
            }
            switch id {
            case "01": #expect(copy.contains("Alexis picks up tomorrow at 3:30 PM"))
            case "02": #expect(copy.contains("Patrick drops the children off tomorrow at 3:30 PM"))
            case "03": #expect(copy.contains("Time not set"))
            case "04", "11": #expect(copy.contains("Starts Mon, Nov 30"))
            case "05": #expect(lines.isEmpty)
            case "07": #expect(lines.count == 2 && copy.contains("Everett") && copy.contains("Elijah"))
            case "14": #expect(copy.contains("Scheduled pickup by Patrick"))
            case "15": #expect(copy.contains("Starts Sat, Dec 5"))
            case "16": #expect(lines.count == 2 && copy.contains("Everett") && copy.contains("Pickup not set for Elijah"))
            case "17": #expect(copy.contains("Driver not set") && !copy.contains("picks up"))
            default: break
            }
        }
        for event in fixture.events ?? [] {
            let record = try #require(data.first { $0.kind == "event" && $0.payload["title"] == event.title })
            let occurrences = EventSchedule.occurrences(overlapping: date...date, in: record, day: day)
            #expect(occurrences.count == 1)
            #expect(occurrences.first?.value.childIDs == children.filter { $0.firstName == event.scope }.map(\.id))
        }
    }

    @Test("Sharing today's range does not merge siblings who have different following stays")
    func divergingFollowingStays() throws {
        let fixture = try Self.fixture("01")
        var data = try records(fixture)
        let children = data.filter { $0.kind == "child" }.map(CustodySetupChild.init)
        let elijah = try #require(children.first { $0.firstName == "Elijah" })
        var change = FamilyRecord(kind: "proposal", payload: [
            "type": "exception", "status": "approved", "child": elijah.id, "start": "2026-12-01",
            "end": "2026-12-01", "replacement": "p", "baseRevision": "10"
        ])
        change.familyID = "stay-preview"
        data.append(change)
        let day = FamilyDay(zone: TimeZone(identifier: "America/Chicago")!)
        let timeline = CustodyTimeline(records: data, zone: day.calendar.timeZone)
        let previews = timeline.stayPreviews(on: fixture.asOf, children: children, deviceCycle: { _ in nil })
        #expect(previews.count == 2)
        #expect(previews.allSatisfy { $0.current.stay.end.map(day.key) == "2026-11-29" })
        #expect(Set(previews.compactMap { $0.next?.end.map(day.key) }) == ["2026-11-30", "2026-12-01"])
    }

    @Test("Moving only transportation preserves the agreed overnight ranges")
    func transportChangeAlone() throws {
        let fixture = try Self.fixture("13")
        let day = FamilyDay(zone: TimeZone(identifier: "America/Chicago")!)
        var data = try records(fixture)
        let index = try #require(data.firstIndex { $0.payload["type"] == "handoff" })
        data[index].payload.removeValue(forKey: "overnightChanges")
        let children = data.filter { $0.kind == "child" }.map(CustodySetupChild.init)
        let timeline = CustodyTimeline(records: data, zone: day.calendar.timeZone)
        let group = try #require(timeline.stayPreviews(on: fixture.asOf, children: children, deviceCycle: { _ in nil }).first)
        #expect(group.next.map { day.key($0.start) } == "2026-11-30")
        let line = try #require(group.transportation.first)
        let now = try #require(day.date(fixture.asOf))
        #expect(line.text(day: day, now: now, locale: Locale(identifier: "en_US"), name: caregiver).contains("Tue, Dec 1"))
    }

    @Test("An agreement changes only when accepted", arguments: ["pending", "declined", "withdrawn", "approved"])
    func requestLifecycle(_ status: String) throws {
        let fixture = try Self.fixture("12")
        let day = FamilyDay(zone: TimeZone(identifier: "America/Chicago")!)
        let data = try records(fixture, status: status)
        let request = try #require(data.first { $0.payload["type"] == "handoff" })
        #expect(request.payload["status"] == status)
        let children = data.filter { $0.kind == "child" }.map(CustodySetupChild.init)
        let timeline = CustodyTimeline(records: data, zone: day.calendar.timeZone)
        let groups = timeline.stayPreviews(on: "2026-11-29", children: children, deviceCycle: { _ in nil })
        let next = try #require(groups.first?.next)
        let starts = status == "approved" ? "2026-12-01" : "2026-11-30"
        #expect(day.key(next.start) == starts)
        #expect(Set(timeline.handoffs(on: starts, childIDs: children.map(\.id)).flatMap(\.childIDs)) == Set(children.map(\.id)))
    }

    @Test("A school errand on the transfer date keeps its own appointment time")
    func independentAppointmentAndCustodyTransfer() throws {
        let fixture = try Self.fixture("01")
        let day = FamilyDay(zone: TimeZone(identifier: "America/Chicago")!)
        var data = try records(fixture)
        let children = data.filter { $0.kind == "child" }.map(CustodySetupChild.init)
        let child = try #require(children.first)
        var errand = FamilyRecord(kind: "proposal", payload: [
            "type": "pickup", "status": "approved", "child": child.id, "replacement": "a",
            "start": "2026-11-30", "pickupMinute": "420", "location": "School", "baseRevision": "10"
        ])
        errand.familyID = "stay-preview"
        data.append(errand)
        let timeline = CustodyTimeline(records: data, zone: day.calendar.timeZone)
        let appointments = timeline.handoffs(on: "2026-11-30", childIDs: [child.id])
        #expect(appointments.map(\.current.minute) == [420, 930])
        let previews = timeline.stayPreviews(on: fixture.asOf, children: children, deviceCycle: { _ in nil })
        let preview = try #require(previews.first)
        #expect(previews.count == 1 && preview.transportation.count == 1)
        let line = try #require(preview.transportation.first)
        let now = try #require(day.date(fixture.asOf))
        let text = line.text(day: day, now: now, locale: Locale(identifier: "en_US"), name: caregiver)
        #expect(text.contains("3:30") && !text.contains("School"))
        #expect(Set(line.childIDs) == Set(children.map(\.id)))

        let transferDay = try #require(day.date("2026-11-30"))
        func home(at minute: Int) -> HomeSnapshot {
            HomeSnapshot(now: day.time(on: transferDay, minute: minute), zone: day.calendar.timeZone,
                         familyID: "stay-preview", accountID: "p", parents: [], records: data)
        }
        #expect(home(at: 480).currentGroups.first?.ownerID == "p")
        #expect(home(at: 930).currentGroups.first?.ownerID == "a")
    }

    @Test("A school appointment does not supply the missing driver of a timed custody handoff")
    func independentAppointmentAndUnassignedDriver() throws {
        let fixture = try Self.fixture("17")
        let day = FamilyDay(zone: TimeZone(identifier: "America/Chicago")!)
        var data = try records(fixture)
        let children = data.filter { $0.kind == "child" }.map(CustodySetupChild.init)
        let child = try #require(children.first)
        var errand = FamilyRecord(kind: "proposal", payload: [
            "type": "pickup", "status": "approved", "child": child.id, "replacement": "a",
            "start": "2026-11-30", "pickupMinute": "420", "location": "School", "baseRevision": "10"
        ])
        errand.familyID = "stay-preview"
        data.append(errand)
        let timeline = CustodyTimeline(records: data, zone: day.calendar.timeZone)
        let previews = timeline.stayPreviews(on: fixture.asOf, children: children, deviceCycle: { _ in nil })
        let preview = try #require(previews.first)
        #expect(preview.transportation.count == 1)
        let line = try #require(preview.transportation.first)
        let now = try #require(day.date(fixture.asOf))
        let text = line.text(day: day, now: now, locale: Locale(identifier: "en_US"), name: caregiver)
        #expect(text.contains("3:30") && text.contains("Driver not set"))

        let transferDay = try #require(day.date("2026-11-30"))
        func home(at minute: Int) -> HomeSnapshot {
            HomeSnapshot(now: day.time(on: transferDay, minute: minute), zone: day.calendar.timeZone,
                         familyID: "stay-preview", accountID: "p", parents: [], records: data)
        }
        #expect(home(at: 480).currentGroups.first?.ownerID == "p")
        #expect(home(at: 930).currentGroups.first?.ownerID == "a")
    }
}
#endif
