#if DEBUG && targetEnvironment(simulator)
import Foundation

extension AppStore {
    /// Both parent accounts reopen the same isolated calendar records and decisions.
    func installHomeFixture(_ scenario: String, parent: FamilyMember, coparent: FamilyMember,
                            makeRecord: (String, [String: String], String, UInt8, Int) -> FamilyRecord) {
        let seeded = Date(timeIntervalSince1970: 1_794_614_400) // Before the November test schedules.
        if scenario.hasPrefix("card-reference-") {
            installHomeCardReference(String(scenario.dropFirst("card-reference-".count)), parent: parent,
                                     coparent: coparent, seeded: seeded, makeRecord: makeRecord)
            return
        }
        let swapReference = scenario.hasPrefix("night-swap-") ? String(scenario.dropFirst("night-swap-".count)) : nil
        let compactQuiet = scenario == "compact-quiet"
        let compactBusy = scenario == "compact-busy"
        let compact = compactQuiet || compactBusy
        let split = scenario == "split"
        var ids = [String]()
        // Each seed supplies ordinary approved cycles to the same calendar used by Home.
        // The anchor is the first Patrick night of a 2–2–3 rotation.
        let cardAnchors: [String]?
        switch scenario {
        case "card-shared-one": cardAnchors = ["2026-11-28"]
        case "card-shared-two", "card-date-only": cardAnchors = ["2026-11-29", "2026-11-29"]
        case "card-shared-three": cardAnchors = Array(repeating: "2026-11-28", count: 3)
        case "card-split-two": cardAnchors = ["2026-11-28", "2026-11-29"]
        case "card-split-three": cardAnchors = ["2026-11-28", "2026-11-29", "2026-11-29"]
        default:
            cardAnchors = swapReference.map { Array(repeating: "2026-11-28", count: $0 == "07-three-children" ? 3 : 2) }
        }
        let longNames = scenario == "card-date-only" || swapReference == "header-long-names"
        let fixtureNames = longNames ? ["Alexandra Rose", "Christopher James"] : ["Everett", "Elijah", "Avery"]
        let names = cardAnchors.map { Array(fixtureNames.prefix($0.count)) }
            ?? (compact || scenario == "events-reference" ? ["Everett", "Elijah"] : ["Everett", "Elijah", "Jordon", "Julio"])
        for (index, name) in names.enumerated() {
            var child = makeRecord("child", ["name": name + " Sherlund", "firstName": name, "lastName": "Sherlund"],
                                   parent.id, UInt8(7 + index), 1)
            child.createdAt = seeded.addingTimeInterval(Double(index))
            records.append(child)
            ids.append(child.id)
            if scenario == "unscheduled" || (swapReference == "night-by-night-pairs" && index == 1) { continue }
            let afternoon = (split && index >= 2) || (compactBusy && index == 1)
            let blocks = afternoon ? [CustodyBlock(firstParent: false, days: 2), .init(firstParent: true, days: 2)] :
                [CustodyBlock(firstParent: true, days: 4), .init(firstParent: false, days: 3)]
            var cycle = CustodyCycle(pattern: compact ? .twoTwoThree : .custom,
                                     anchor: compact ? "2026-11-28" : "2026-11-25", zoneID: familyZone.identifier,
                                     parentA: parent.id, parentB: coparent.id, startsWithA: !afternoon,
                                     alternateChoiceA: true, blocks: compact ? [] : blocks,
                                     handoffMinute: compactQuiet ? nil : (afternoon ? 900 : 540),
                                     startsAtFirstBlock: compact ? true : nil)
            cycle.handoffLocation = afternoon ? "Library" : "Alexis’s home"
            if let cardAnchors {
                cycle.pattern = .twoTwoThree
                cycle.anchor = cardAnchors[index]
                cycle.startsAtFirstBlock = true
                cycle.handoffMinute = 540
                cycle.blocks = []
                if scenario == "card-date-only" {
                    cycle.handoffMinute = nil
                    cycle.handlingParentID = parent.id
                }
                if scenario == "card-split-three", index == 2 {
                    cycle.pattern = .custom
                    cycle.blocks = [.init(firstParent: true, days: 1), .init(firstParent: false, days: 2),
                                    .init(firstParent: true, days: 2), .init(firstParent: false, days: 2)]
                }
            }
            guard let encoded = try? cycle.encoded() else { return }
            var proposal = makeRecord("proposal", ["type": "cycle", "status": "approved", "cycle": encoded,
                                       "start": cycle.anchor, "child": child.id, "proposer": parent.id,
                                       "recipient": coparent.id, "baseRevision": String(index)], parent.id, UInt8(12 + index), 2)
            proposal.createdAt = seeded
            records.append(proposal)
        }
        if let swapReference {
            installPendingNightSwaps(swapReference, children: ids, parent: parent, coparent: coparent, makeRecord: makeRecord)
            return
        }
        guard scenario != "unscheduled", cardAnchors == nil else { return }
        func event(_ value: CalendarEventValue, id: UInt8, created: String, author: FamilyMember) {
            var record = makeRecord("event", value.payload, author.id, id, 1)
            record.createdAt = (try? Date(created, strategy: .iso8601)) ?? seeded
            records.append(record)
        }
        if scenario == "events-reference" {
            var visit = CalendarEventValue(date: "2026-11-30")
            visit.title = "New event"
            visit.allDay = false
            visit.endDate = "2026-12-03"
            visit.childIDs = ids
            event(visit, id: 22, created: "2026-11-20T18:00:00Z", author: parent)
            var appointment = CalendarEventValue(date: "2026-12-01")
            appointment.title = "Test"
            appointment.childIDs = [ids[0]]
            appointment.allDay = false
            event(appointment, id: 23, created: "2026-11-20T18:00:00Z", author: parent)
            var earlyAppointment = appointment
            earlyAppointment.title = "Morning checkup"
            earlyAppointment.minute = 8 * 60
            earlyAppointment.endMinute = 9 * 60
            event(earlyAppointment, id: 25, created: "2026-11-21T18:00:00Z", author: parent)
            appointment.date = "2027-06-15"
            appointment.title = "Summer practice"
            appointment.minute = 15 * 60 + 30
            event(appointment, id: 24, created: "2026-11-21T18:00:00Z", author: coparent)
            return
        }
        if compact {
            let sender = compactQuiet ? parent : coparent
            let recipient = compactQuiet ? coparent : parent
            let alexisNights: Set<String> = ["2026-11-30", "2026-12-01"]
            let patrickNights: Set<String> = ["2026-12-02", "2026-12-03"]
            let nights = SwapNights(taking: compactQuiet ? alexisNights : patrickNights,
                                    giving: compactQuiet ? patrickNights : alexisNights)
            let scope = compactQuiet ? ids : [ids[0]]
            guard var swap = try? nights.fields(takerID: sender.id, otherID: recipient.id),
                  let encoded = try? JSONEncoder().encode(scope) else { return }
            swap.merge(["type": "swap", "title": "Swap days", "status": "pending", "child": scope[0],
                        "childIDs": String(decoding: encoded, as: UTF8.self), "proposer": sender.id,
                        "recipient": recipient.id, "baseRevision": String(approvedRevision),
                        "submittedAt": "2026-11-29T14:00:00Z"]) { _, new in new }
            var pending = makeRecord("proposal", swap, sender.id, 25, 1)
            pending.createdAt = (try? Date("2026-11-29T14:00:00Z", strategy: .iso8601)) ?? seeded
            records.append(pending)
            if compactQuiet {
                var priorEvent = CalendarEventValue(date: "2026-11-20")
                priorEvent.title = "Library visit"
                event(priorEvent, id: 22, created: "2026-11-17T15:00:00Z", author: parent)
                var karate = CalendarEventValue(date: "2026-12-10")
                karate.title = "Karate Practice"
                event(karate, id: 23, created: "2026-11-29T17:25:00Z", author: parent)
                swap["status"] = "withdrawn"
                var withdrawn = makeRecord("proposal", swap, sender.id, 27, 2)
                withdrawn.createdAt = pending.createdAt
                withdrawn.resolvedAt = try? Date("2026-11-29T18:32:00Z", strategy: .iso8601)
                records.append(withdrawn)
                return
            }
        }
        let comingUpWeek = scenario == "coming-up-week" || compactBusy
        var closure = CalendarEventValue(date: "2026-11-25")
        closure.title = "Thanksgiving Break"
        closure.category = "closure"
        closure.endDate = comingUpWeek ? "2026-11-30" : "2026-11-27"
        closure.childIDs = ids
        event(closure, id: 22, created: "2026-11-20T18:00:00Z", author: coparent)
        var soccer = CalendarEventValue(date: comingUpWeek ? "2026-11-29" : "2026-11-28")
        soccer.title = "Soccer practice"
        soccer.childIDs = [ids[0]]
        soccer.category = "other"
        soccer.allDay = false
        soccer.minute = 600
        soccer.endMinute = 660
        soccer.location = "Community field"
        event(soccer, id: 23, created: "2026-11-26T00:00:00Z", author: parent)

        if comingUpWeek {
            let events: [(id: UInt8, title: String, date: String, startMinute: Int?)] = [
                (30, "Breakfast club", "2026-11-29", 420),
                (31, "Book fair", "2026-12-02", nil),
                (32, "Winter concert", "2026-12-05", nil),
                (33, "Sunday fundraiser", "2026-12-06", 0)
            ]
            for item in events {
                var value = CalendarEventValue(date: item.date)
                value.title = item.title
                if let minute = item.startMinute {
                    value.allDay = false
                    value.minute = minute
                    value.endMinute = minute + 60
                }
                event(value, id: item.id, created: "2026-11-17T18:00:00Z", author: parent)
            }
            return
        }

        var prior = makeRecord("proposal", ["type": "pickup", "status": "approved", "child": ids[0],
                               "start": "2026-11-25", "pickupMinute": "540", "replacement": parent.id,
                               "proposer": parent.id, "recipient": coparent.id, "baseRevision": "4"],
                               parent.id, 27, 2)
        prior.createdAt = (try? Date("2026-11-24T18:00:00Z", strategy: .iso8601)) ?? seeded
        prior.resolvedAt = try? Date("2026-11-26T22:30:00Z", strategy: .iso8601)
        records.append(prior)
        guard scenario != "quiet" else { return }
        func pending(_ fields: [String: String], sender: FamilyMember, recipient: FamilyMember, id: UInt8) {
            let submitted = id == 25 ? "2026-11-27T14:15:00Z" : "2026-11-27T12:30:00Z"
            var payload = fields
            payload["status"] = "pending"
            payload["child"] = ids[0]
            payload["proposer"] = sender.id
            payload["recipient"] = recipient.id
            payload["submittedAt"] = submitted
            payload["baseRevision"] = String(approvedRevision)
            var offer = makeRecord("proposal", payload, sender.id, id, 1)
            offer.createdAt = (try? Date(submitted, strategy: .iso8601)) ?? seeded
            records.append(offer)
        }
        if scenario != "waiting" {
            let nights = SwapNights(taking: ["2026-12-03", "2026-12-04"], giving: ["2026-12-06", "2026-12-07"])
            if var fields = try? nights.fields(takerID: coparent.id, otherID: parent.id),
               let children = try? JSONEncoder().encode(split ? Array(ids.prefix(2)) : ids) {
                fields["type"] = "swap"
                fields["title"] = "Swap days"
                fields["childIDs"] = String(decoding: children, as: UTF8.self)
                pending(fields, sender: coparent, recipient: parent, id: 25)
            }
        }
        pending(["type": "pickup", "title": "Pickup change", "start": "2026-12-01", "pickupMinute": "540",
                 "replacement": coparent.id], sender: parent, recipient: coparent, id: 26)
    }

    private func installPendingNightSwaps(_ scenario: String, children: [String], parent: FamilyMember,
                                          coparent: FamilyMember,
                                          makeRecord: (String, [String: String], String, UInt8, Int) -> FamilyRecord) {
        typealias Offer = (sender: FamilyMember, children: [String], taking: Set<String>, giving: Set<String>)
        func dates(_ month: String, _ days: Int...) -> Set<String> {
            Set(days.map { String(format: "%@-%02d", month, $0) })
        }
        let dec = "2026-12", jan = "2027-01", feb = "2027-02", mar = "2027-03"
        let offers: [Offer]
        switch scenario {
        case "header", "header-long-names":
            offers = [(parent, children, dates("2028-02", 16, 17), dates("2028-02", 9, 10))]
        case "01-two-pending-swaps":
            offers = [(parent, children, dates(dec, 9, 10, 11), dates(dec, 2, 3, 4)),
                      (parent, children, dates(feb, 6, 7, 13, 14, 15), dates(jan, 29, 30, 31).union(dates(feb, 1, 2)))]
        case "home-preview-overflow":
            offers = [(parent, children, dates(dec, 9, 10, 11), dates(dec, 2, 3, 4)),
                      (parent, children, dates("2028-02", 16, 17), dates("2028-02", 9, 10)),
                      (parent, [children[0]], dates("2028-03", 8), dates("2028-03", 1)),
                      (parent, [children[1]], dates("2028-04", 12), dates("2028-04", 5))]
        case "split-current-assignment", "night-by-night-pairs":
            offers = [(parent, children, dates(dec, 9), dates(dec, 2))]
        case "night-by-night":
            offers = [(parent, children, dates(dec, 9, 10, 11), dates(dec, 2, 3, 4))]
        case "02-single-night-swap":
            offers = [(parent, [children[0]], dates(dec, 15), dates(dec, 17))]
        case "03-alexis-requests":
            offers = [(coparent, [children[1]], dates(dec, 16, 17, 18), dates(dec, 23, 24, 25))]
        case "04-unequal-nights":
            offers = [(parent, children, dates(dec, 21, 22), dates(dec, 23, 24, 25))]
        case "05-split-dates":
            offers = [(parent, [children[1]], dates(dec, 5, 14, 15, 19), dates(dec, 7, 8, 17, 18))]
        case "06-across-new-years":
            offers = [(coparent, children, dates(dec, 31).union(dates(jan, 1, 2)), dates(jan, 8, 9, 10))]
        case "07-three-children":
            offers = [(parent, children, dates(mar, 19, 20, 21), dates(mar, 26, 27, 28))]
        case "08-different-recipients":
            offers = [(parent, [children[0]], dates(dec, 1), dates(dec, 3)),
                      (coparent, [children[1]], dates(dec, 7, 8), dates(dec, 14, 15))]
        default: return
        }
        // Establish each child's agreed nights first. The proposal may only exchange nights
        // that the other parent currently has, including dates months beyond the visible week.
        let timeline = CustodyTimeline(records: records, zone: familyZone)
        var exceptionID: UInt8 = 40
        for offer in offers {
            let reviewer = offer.sender.id == parent.id ? coparent : parent
            for (nights, owner) in [(offer.taking, reviewer), (offer.giving, offer.sender)] {
                for child in offer.children {
                    for night in nights.sorted() where timeline.monthCustody(on: night, child: child, device: nil).overnightOwner != owner.id {
                        // Elijah's December 2 overnight is still unassigned in the distinct-transition fixture.
                        if scenario == "night-by-night-pairs", child == children[1], night == "2026-12-02" { continue }
                        records.append(makeRecord("proposal", ["type": "exception", "status": "approved", "start": night,
                            "end": night, "child": child, "replacement": owner.id, "proposer": parent.id,
                            "recipient": coparent.id, "baseRevision": String(approvedRevision)], parent.id, exceptionID, 2))
                        exceptionID += 1
                    }
                }
            }
        }
        let sent = scenario == "header" || scenario == "header-long-names" ? "2026-11-29T12:00:00Z" : "2026-11-30T12:00:00Z"
        for (index, offer) in offers.enumerated() {
            let reviewer = offer.sender.id == parent.id ? coparent : parent
            let exchange = SwapNights(taking: offer.taking, giving: offer.giving)
            guard var fields = try? exchange.fields(takerID: offer.sender.id, otherID: reviewer.id),
                  let scope = try? JSONEncoder().encode(offer.children) else { return }
            fields.merge(["type": "swap", "title": "Swap days", "status": "pending", "proposer": offer.sender.id,
                          "recipient": reviewer.id, "child": offer.children[0], "childIDs": String(decoding: scope, as: UTF8.self),
                          "baseRevision": String(approvedRevision), "submittedAt": sent]) { _, new in new }
            var request = makeRecord("proposal", fields, offer.sender.id, UInt8(25 + index), 1)
            request.createdAt = (try? Date(sent, strategy: .iso8601)) ?? request.createdAt
            records.append(request)
        }
        // These approved exceptions agree with part of a pending exchange for just one sibling.
        let adjustments: [(child: String, night: String, owner: FamilyMember)]
        switch scenario {
        case "split-current-assignment":
            adjustments = [(children[0], "2026-12-09", parent)]
        case "night-by-night":
            adjustments = [(children[1], "2026-12-02", coparent), (children[1], "2026-12-09", parent)]
        default: adjustments = []
        }
        for (child, night, owner) in adjustments {
            var adjustment = makeRecord("proposal", ["type": "exception", "status": "approved",
                "child": child, "start": night, "end": night, "replacement": owner.id,
                "proposer": coparent.id, "recipient": parent.id, "baseRevision": String(approvedRevision)],
                coparent.id, exceptionID, 2)
            adjustment.createdAt = (try? Date("2026-11-30T14:00:00Z", strategy: .iso8601)) ?? adjustment.createdAt
            records.append(adjustment)
            exceptionID += 1
        }
    }

    /// Approved Home reference week, Sunday Nov 29 through Saturday Dec 5.
    /// Seed the agreements and one-off time edits that a family could actually save.
    private func installHomeCardReference(_ scenario: String, parent: FamilyMember, coparent: FamilyMember, seeded: Date,
                                          makeRecord: (String, [String: String], String, UInt8, Int) -> FamilyRecord) {
        let weeks: [String]
        switch scenario {
        case "01-one-quiet", "02-one-pickup": weeks = ["PAAPPPA"]
        case "03-two-shared-quiet", "04-two-shared-pickup": weeks = ["PAAPPPA", "PAAPPPA"]
        case "05-two-split-quiet": weeks = ["AAAPPPA", "PPAAPPP"]
        case "06-two-split-pickup": weeks = ["PAAPPPA", "PPAAPPP"]
        case "07-two-simultaneous": weeks = ["PAAPPPA", "PPPAPPP"]
        case "08-three-shared-quiet", "09-three-shared-pickup": weeks = Array(repeating: "PAAPPPA", count: 3)
        case "10-three-split-quiet": weeks = ["AAAPPPA", "PPAAPPP", "AAAPPAA"]
        case "11-three-mixed-pickups", "13-between-pickups", "14-three-individual-pickups":
            weeks = ["PAAPPPA", "PPPAPPP", "PAAPPAA"]
        case "12-after-final-pickup": weeks = ["PAAPPPA", "PPAAPPP", "PAAPPAA"]
        default: return
        }
        var childIDs = [String]()
        let names = ["Everett", "Elijah", "Avery"]
        for (index, week) in weeks.enumerated() {
            let name = names[index]
            var child = makeRecord("child", ["name": name + " Sherlund", "firstName": name, "lastName": "Sherlund"],
                                   parent.id, UInt8(7 + index), 1)
            child.createdAt = seeded.addingTimeInterval(Double(index))
            records.append(child)
            childIDs.append(child.id)
            // The following week is shared so the six-night swap below is valid for every sibling.
            let rotation = week + "PPAAAPP"
            let cycle = CustodyCycle(pattern: .custom, anchor: "2026-11-29", zoneID: familyZone.identifier,
                                     parentA: parent.id, parentB: coparent.id, startsWithA: week.first == "P",
                                     alternateChoiceA: true, blocks: rotation.map { CustodyBlock(firstParent: $0 == "P", days: 1) },
                                     handoffMinute: 540)
            guard let encoded = try? cycle.encoded() else { return }
            var agreement = makeRecord("proposal", ["type": "cycle", "status": "approved", "cycle": encoded, "start": cycle.anchor,
                                       "child": child.id, "proposer": parent.id, "recipient": coparent.id, "baseRevision": "1"],
                                       parent.id, UInt8(12 + index), 2)
            agreement.createdAt = seeded
            records.append(agreement)
        }
        let timeline = CustodyTimeline(records: records, zone: familyZone)
        let differentTimes = ["11-three-mixed-pickups", "13-between-pickups", "14-three-individual-pickups"]
        if differentTimes.contains(scenario) {
            var overrides = [(child: 1, minute: 15 * 60 + 30)]
            if scenario == "14-three-individual-pickups" { overrides.append((child: 2, minute: 11 * 60)) }
            for override in overrides {
                let child = childIDs[override.child]
                guard let exchange = timeline.handoffs(on: "2026-12-02", childIDs: [child]).first else { return }
                var changed = exchange.current
                changed.minute = override.minute
                guard var fields = try? exchange.proposalFields(proposed: changed, children: [child]) else { return }
                fields.merge(["status": "approved", "proposer": parent.id, "recipient": coparent.id, "baseRevision": "4"]) { _, new in new }
                var edit = makeRecord("proposal", fields, parent.id, UInt8(19 + override.child), 2)
                edit.createdAt = seeded
                records.append(edit)
            }
        }
        let nights = SwapNights(taking: ["2026-12-08", "2026-12-09", "2026-12-10"],
                                giving: ["2026-12-06", "2026-12-07", "2026-12-11"])
        guard var fields = try? nights.fields(takerID: parent.id, otherID: coparent.id),
              let children = try? JSONEncoder().encode(childIDs) else { return }
        fields.merge(["type": "swap", "title": "Swap days", "status": "pending", "child": childIDs[0],
                      "childIDs": String(decoding: children, as: UTF8.self), "proposer": parent.id, "recipient": coparent.id,
                      "baseRevision": String(approvedRevision), "submittedAt": "2026-11-29T14:00:00Z"]) { _, new in new }
        var request = makeRecord("proposal", fields, parent.id, 25, 1)
        request.createdAt = seeded
        records.append(request)
    }
}
#endif
