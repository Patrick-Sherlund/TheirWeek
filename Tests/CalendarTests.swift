import Foundation
import Testing
@testable import TheirWeek

struct CalendarTests {
    private let local = FamilyDay(zone: TimeZone(identifier: "America/Chicago")!)

    private let handoffChildren = ["Everett", "Elijah", "Jordon", "Julio"]
    private let friday = "2026-11-27"

    private func novemberAgreement(child: String, reversed: Bool = false, batch: String? = "family-setup",
                                   driver: String? = nil) throws -> FamilyRecord {
        var cycle = rule(.custom, on: "2026-11-23")
        cycle.parentA = "Patrick"
        cycle.parentB = "Alexis"
        cycle.blocks = [false, true].map { .init(firstParent: reversed ? !$0 : $0, days: $0 ? 2 : 4) }
        cycle.handoffMinute = 540
        cycle.handoffLocation = "Alexis’s home"
        cycle.handlingParentID = driver
        var agreement = FamilyRecord(kind: "proposal", payload: ["type": "cycle", "status": "approved",
            "baseRevision": "1", "start": cycle.anchor, "cycle": try cycle.encoded(), "child": child])
        agreement.custodySetupID = batch
        return agreement
    }

    @Test func acceptedChildSubsetReplacesOnlyItsPickupWithBothStaysAndOvernightsPreserved() throws {
        let cycles = try handoffChildren.map { try novemberAgreement(child: $0, driver: "Patrick") }
        let agreed = CustodyTimeline(records: cycles, zone: local.calendar.timeZone)
        let pickup = try #require(agreed.handoffs(on: friday, childIDs: handoffChildren).first)
        #expect(pickup.sourceID == "Alexis" && pickup.recipientID == "Patrick" && pickup.current.actorID == "Patrick")
        let children = handoffChildren.map(child(named:))
        let stay = try #require(agreed.familyStays(on: friday, children: children) { _ in nil }.first)
        let stayHandoffs = agreed.handoffs(for: stay, childIDs: handoffChildren)
        #expect(stayHandoffs.map(\.direction) == [.pickup, .dropoff])
        #expect(stayHandoffs.map(\.current.actorID) == ["Patrick", "Patrick"])

        let ids = Array(handoffChildren.prefix(2))
        var proposed = pickup.current
        proposed.location = "School entrance"
        proposed.minute = 600
        var edit = FamilyRecord(kind: "proposal", payload: try pickup.proposalFields(proposed: proposed, children: ids))
        edit.payload["baseRevision"] = "4"
        for status in ["pending", "withdrawn", "declined"] {
            edit.payload["status"] = status
            let untouched = CustodyTimeline(records: cycles + [edit], zone: local.calendar.timeZone)
            #expect(untouched.handoffs(on: friday, childIDs: handoffChildren) == [pickup])
        }
        try agreed.validateHandoffRequest(edit)
        edit.payload["status"] = "approved"
        let updated = CustodyTimeline(records: cycles + [edit], zone: local.calendar.timeZone)
        let groups = updated.handoffs(on: friday, childIDs: handoffChildren)
        #expect(groups.map(\.childIDs) == [Array(handoffChildren.suffix(2)), ids])
        #expect(groups.map(\.current.minute) == [540, 600])
        #expect(groups.map(\.current.location) == ["Alexis’s home", "School entrance"])
        #expect(groups.allSatisfy { $0.sourceID == "Alexis" && $0.recipientID == "Patrick" })
        let display = updated.familyStays(on: friday, children: children) { _ in nil }
        #expect(display.count == 2)
        #expect(Set(display.compactMap { $0.dayHandoff?.location }) == ["School entrance", "Alexis’s home"])
        #expect(display.allSatisfy { $0.stay.parentID == "Patrick" && $0.dayHandoff?.sourceID == "Alexis" })
        let cards = FamilyCustodyStay.groupedByOvernight(display, childOrder: children)
        #expect(cards.map(\.children) == [children])
        let card = try #require(cards.first)
        #expect(card.pickups.map(\.childIDs) == display.flatMap(\.pickups).map(\.childIDs))
        #expect(card.pickups.map(\.pickup) == display.flatMap(\.pickups).map(\.pickup))
        #expect(updated.handoffs(on: "2026-11-29", childIDs: handoffChildren) == agreed.handoffs(on: "2026-11-29", childIDs: handoffChildren))
        #expect(throws: WeekError.self) { try updated.validateHandoffRequest(edit) }
        let stale = updated.issue(for: pickup, proposed: proposed, children: ids)
        #expect(stale?.message.contains("time and location") == true)

        // A delegate handles the same occurrence without acquiring that night.
        var delegated = proposed
        delegated.actorID = "Morgan"
        var second = FamilyRecord(kind: "proposal", payload: try groups[1].proposalFields(proposed: delegated, children: ids))
        try updated.validateHandoffRequest(second)
        second.payload["baseRevision"] = "5"
        second.payload["status"] = "approved"
        let final = CustodyTimeline(records: cycles + [edit, second], zone: local.calendar.timeZone)
        let row = try #require(final.handoffs(on: friday, childIDs: ids).first)
        #expect(row.current.actorID == "Morgan" && row.sourceID == "Alexis" && row.recipientID == "Patrick")
        #expect(final.monthCustody(on: friday, child: ids[0]).overnightOwner == "Patrick")
    }

    @Test func handoffIdentitySeparatesIndependentAgreementsAndOppositeTransfers() throws {
        let split = try handoffChildren.enumerated().map { index, id in try novemberAgreement(child: id, reversed: index > 1) }
        let timeline = CustodyTimeline(records: split, zone: local.calendar.timeZone)
        let rows = timeline.handoffs(on: friday, childIDs: handoffChildren)
        #expect(rows.map(\.sourceID) == ["Alexis", "Patrick"])
        #expect(rows.map(\.recipientID) == ["Patrick", "Alexis"])
        #expect(rows.map(\.current.minute) == [540, 540])
        #expect(rows.map(\.childIDs) == [Array(handoffChildren.prefix(2)), Array(handoffChildren.suffix(2))])
        let individualRotations = try handoffChildren.map { try novemberAgreement(child: $0, batch: nil) }
        let compatible = CustodyTimeline(records: individualRotations, zone: local.calendar.timeZone)
        #expect(compatible.handoffs(on: friday, childIDs: handoffChildren).map(\.childIDs) == [handoffChildren])
        #expect(timeline.handoffs(on: "2026-11-26", childIDs: handoffChildren).isEmpty)
        let row = try #require(rows.first)
        var proposed = row.current
        proposed.date = "2026-11-28"
        let issue = timeline.issue(for: row, proposed: proposed, children: row.childIDs)
        #expect(issue == .overnight(date: friday, children: Array(handoffChildren.prefix(2)), agreed: "Patrick", wouldBe: "Alexis"))
    }

    @Test func movedIndependentPickupRetainsOriginIdentityAndUpdatesBothDates() throws {
        let child = "Everett"
        let cycle = try novemberAgreement(child: child)
        let independent = FamilyRecord(kind: "proposal", payload: ["type": "pickup", "status": "approved",
            "child": child, "start": friday, "pickupMinute": "720", "location": "Library", "replacement": "Morgan"])
        let agreed = CustodyTimeline(records: [cycle, independent], zone: local.calendar.timeZone)
        let rows = agreed.handoffs(on: friday, childIDs: [child])
        #expect(rows.count == 2)
        let original = try #require(rows.filter(\.isIndependent).first)
        var moved = original.current
        moved.date = "2026-11-28"
        #expect(agreed.issue(for: original, proposed: moved, children: [child]) == nil)
        var change = FamilyRecord(kind: "proposal", payload: try original.proposalFields(proposed: moved, children: [child]))
        try agreed.validateHandoffRequest(change)
        change.payload["status"] = "approved"
        change.payload["baseRevision"] = "2"
        let updated = CustodyTimeline(records: [cycle, independent, change], zone: local.calendar.timeZone)
        let destination = try #require(updated.handoffs(on: moved.date, childIDs: [child]).first)
        #expect(destination.anchor == friday && destination.references[child] == independent.id)
        #expect(updated.handoffs(on: friday, childIDs: [child]).first?.isIndependent == false)
        #expect(updated.monthCustody(on: friday, child: child).pickup?.parentID == "Patrick")
        #expect(updated.monthCustody(on: moved.date, child: child).pickup?.parentID == "Morgan")
        #expect(updated.monthCustody(on: moved.date, child: child).overnightOwner == "Patrick")
    }

    private func christmasCycles(driver: String? = nil) throws -> [FamilyRecord] {
        var cycle = rule(.twoTwoThree, on: "2026-11-30")
        cycle.parentA = "Patrick"
        cycle.parentB = "Alexis"
        cycle.handoffMinute = 540
        cycle.handlingParentID = driver
        return try handoffChildren.map { child in
            FamilyRecord(kind: "proposal", payload: ["type": "cycle", "status": "approved", "baseRevision": "1",
                "child": child, "start": cycle.anchor, "cycle": try cycle.encoded()])
        }
    }

    @Test(arguments: ["2026-12-24", "2026-12-26", "2026-12-27"])
    func christmasHandoffAndOvernightsShareOneChildScopedAgreement(destination: String) throws {
        let agreed = try christmasCycles()
        let timeline = CustodyTimeline(records: agreed, zone: local.calendar.timeZone)
        let originalDate = "2026-12-25", selected = ["Everett", "Julio"]
        let row = try #require(timeline.handoffs(on: originalDate, childIDs: handoffChildren).first)
        var moved = row.current
        moved.date = destination
        moved.location = "House"
        let changes = try timeline.handoffOvernightChanges(for: row, proposed: moved, children: selected)
        let grouped = HandoffOvernightChange.grouped(changes, day: local)
        let early = destination < originalDate
        let nights = early ? [destination] : destination == "2026-12-26" ? [originalDate] : [originalDate, "2026-12-26"]
        #expect(grouped == [.init(dates: nights, childIDs: selected, current: early ? "Patrick" : "Alexis",
                                  proposed: early ? "Alexis" : "Patrick")])
        #expect(changes.count == selected.count * nights.count)
        var request = FamilyRecord(kind: "proposal", payload: try row.proposalFields(proposed: moved, children: selected,
                                                                                  overnightChanges: changes))
        request.payload["baseRevision"] = "2"
        try timeline.validateHandoffRequest(request)
        for status in ["pending", "declined", "withdrawn", "approved"] {
            request.payload["status"] = status
            let updated = CustodyTimeline(records: agreed + [request], zone: local.calendar.timeZone)
            let accepted = status == "approved"
            let remaining = accepted ? ["Elijah", "Jordon"] : handoffChildren
            #expect(updated.handoffs(on: originalDate, childIDs: handoffChildren).map(\.childIDs) == [remaining])
            #expect(updated.handoffs(on: destination, childIDs: handoffChildren).map(\.childIDs) == (accepted ? [selected] : []))
            for night in nights {
                for child in handoffChildren {
                    let expected = accepted && selected.contains(child) ? grouped[0].proposed : grouped[0].current
                    #expect(updated.monthCustody(on: night, child: child).overnightOwner == expected)
                    #expect(updated.custody(on: try #require(local.date(night)), child: child).overnightOwner == expected)
                }
            }
            if accepted {
                let arrival = try #require(updated.handoffs(on: destination, childIDs: selected).first)
                #expect(arrival.current == moved && arrival.anchor == originalDate && arrival.sourceID == "Patrick")
                var another = moved
                another.minute = 600
                let plain = try updated.handoffOvernightChanges(for: arrival, proposed: another, children: selected)
                #expect(plain.isEmpty)
                try updated.validateHandoffRequest(.init(kind: "proposal", payload: try arrival.proposalFields(proposed: another, children: selected)))
                let arrivalDate = try #require(local.date(destination))
                let stay = try #require(updated.stay(containing: arrivalDate, child: selected[0]))
                #expect(stay.parentID == "Alexis" && local.key(stay.start) == destination)
                #expect(stay.handoffs.contains { local.key($0.pickup.time) == destination && $0.pickup.location == "House" })
                #expect(updated.monthCustody(on: "2026-12-27", child: selected[0]).overnightOwner == "Alexis")
            }
        }
    }

    @Test func combinedHandoffUsesSourceAndDestinationRegardlessOfDriverAndRevalidatesTerms() throws {
        let records = try christmasCycles(driver: "Patrick")
        let timeline = CustodyTimeline(records: records, zone: local.calendar.timeZone)
        let row = try #require(timeline.handoffs(on: "2026-12-25", childIDs: handoffChildren).first)
        #expect(row.direction == .dropoff)
        var moved = row.current
        moved.date = "2026-12-27"
        moved.actorID = "Morgan"
        for count in [1,4] {
            let selected = Array(handoffChildren.prefix(count))
            let effects = try timeline.handoffOvernightChanges(for: row, proposed: moved, children: selected)
            #expect(effects.count == 2 * count && effects.allSatisfy { $0.current == "Alexis" && $0.proposed == "Patrick" })
            var request = FamilyRecord(kind: "proposal", payload: try row.proposalFields(proposed: moved, children: selected,
                                                                                         overnightChanges: effects))
            try timeline.validateHandoffRequest(request)
            request.payload.removeValue(forKey: "overnightChanges")
            #expect(throws: WeekError.self) { try timeline.validateHandoffRequest(request) }
            request.payload["overnightChanges"] = String(decoding: try JSONEncoder().encode(effects + effects), as: UTF8.self)
            #expect(throws: WeekError.self) { try timeline.validateHandoffRequest(request) }
        }
        var crossed = moved
        crossed.date = "2026-12-29"
        let blocked = timeline.issue(for: row, proposed: crossed, children: ["Everett"])
        guard case .unavailable(let reason) = blocked else { Issue.record("A subsequent transport should block the move"); return }
        #expect(reason.contains("Dec 28") && reason.contains("pickup"))
        var reservation = FamilyRecord(kind: "proposal", payload: ["type":"exception", "status":"pending",
            "child":"Everett","start":"2026-12-26","end":"2026-12-26","replacement":"Patrick"])
        let refreshed = CustodyTimeline(records: records + [reservation], zone: local.calendar.timeZone)
        #expect(throws: WeekError.self) { try refreshed.handoffOvernightChanges(for: row, proposed: moved, children: handoffChildren) }
        #expect(try refreshed.handoffOvernightChanges(for: row, proposed: moved, children: ["Julio"]).count == 2)
        reservation.payload["status"] = "approved"
        reservation.payload["baseRevision"] = "3"
        let revised = CustodyTimeline(records: records + [reservation], zone: local.calendar.timeZone)
        let oldTerms = try timeline.handoffOvernightChanges(for: row, proposed: moved, children: handoffChildren)
        let stale = FamilyRecord(kind: "proposal", payload: try row.proposalFields(proposed: moved, children: handoffChildren,
                                                                                   overnightChanges: oldTerms))
        #expect(throws: WeekError.self) { try revised.validateHandoffRequest(stale) }
    }

    @Test func sharedChristmasPickupCanHaveDifferentAgreedEffectsForDifferentSiblings() throws {
        let children = ["Everett","Julio"]
        var records = try christmasCycles()
        // Julio already has two explicitly agreed overnights, without an additional
        // physical handoff. The shared Friday pickup remains the only one being moved.
        for (date, parent) in [("2026-12-26","Patrick"), ("2026-12-27","Alexis")] {
            records.append(.init(kind: "proposal", payload: ["type":"exception", "status":"approved",
                "baseRevision":"2", "child":"Julio", "start":date, "end":date, "replacement":parent]))
        }
        let timeline = CustodyTimeline(records: records, zone: local.calendar.timeZone)
        let original = try #require(timeline.handoffs(on: "2026-12-25", childIDs: children).first)
        var proposed = original.current
        proposed.date = "2026-12-27"
        let changes = try timeline.handoffOvernightChanges(for: original, proposed: proposed, children: children)
        #expect(HandoffOvernightChange.grouped(changes, day: local) == [
            .init(dates: ["2026-12-25"], childIDs: children, current: "Alexis", proposed: "Patrick"),
            .init(dates: ["2026-12-26"], childIDs: ["Everett"], current: "Alexis", proposed: "Patrick")
        ])
        var request = FamilyRecord(kind: "proposal", payload: try original.proposalFields(proposed: proposed, children: children,
                                                                                          overnightChanges: changes))
        try timeline.validateHandoffRequest(request)
        request.payload["status"] = "approved"
        request.payload["baseRevision"] = "3"
        let updated = CustodyTimeline(records: records + [request], zone: local.calendar.timeZone)
        #expect(updated.handoffs(on: proposed.date, childIDs: children).map(\.childIDs) == [children])
        for child in children {
            #expect(updated.monthCustody(on: "2026-12-25", child: child).overnightOwner == "Patrick")
            #expect(updated.monthCustody(on: "2026-12-26", child: child).overnightOwner == "Patrick")
            #expect(updated.monthCustody(on: "2026-12-27", child: child).overnightOwner == "Alexis")
        }
    }

    @Test func shiftingAnOvernightPreservesAnIndependentPickupAndItsAcceptedEdits() throws {
        let child = "Everett"
        var records = try christmasCycles()
        records.append(.init(kind: "proposal", payload: ["type":"pickup", "status":"approved", "baseRevision":"2",
            "child":child, "start":"2026-12-25", "pickupMinute":"810", "replacement":"Morgan", "location":"Library"]))
        let baseline = CustodyTimeline(records: records, zone: local.calendar.timeZone)
        let rows = baseline.handoffs(on: "2026-12-25", childIDs: [child])
        let independent = try #require(rows.first { $0.isIndependent })
        var independentTerms = independent.current
        independentTerms.location = "Library entrance"
        independentTerms.minute = 825
        var amendment = FamilyRecord(kind: "proposal", payload: try independent.proposalFields(proposed: independentTerms, children: [child]))
        amendment.payload.merge(["status":"approved", "baseRevision":"3"]) { _, new in new }
        records.append(amendment)
        let original = try #require(rows.first(where: { !$0.isIndependent }))
        var delayed = original.current
        delayed.date = "2026-12-26"
        let timeline = CustodyTimeline(records: records, zone: local.calendar.timeZone)
        let changes = try timeline.handoffOvernightChanges(for: original, proposed: delayed, children: [child])
        var combined = FamilyRecord(kind: "proposal", payload: try original.proposalFields(proposed: delayed, children: [child], overnightChanges: changes))
        combined.payload.merge(["status":"approved", "baseRevision":"4"]) { _, new in new }
        let updated = CustodyTimeline(records: records + [combined], zone: local.calendar.timeZone)
        let unaffected = try #require(updated.handoffs(on: "2026-12-25", childIDs: [child]).first)
        #expect(unaffected.isIndependent && unaffected.current == independentTerms && unaffected.acceptedEditID == amendment.id)
        #expect(updated.monthCustody(on: "2026-12-25", child: child).overnightOwner == "Patrick")
    }

    @Test func combinedReservationsCheckEachChildAndEachNightInBothDirections() throws {
        let selected = ["Everett","Julio"]
        let timeline = CustodyTimeline(records: try christmasCycles(), zone: local.calendar.timeZone)
        let original = try #require(timeline.handoffs(on: "2026-12-25", childIDs: selected).first)
        var proposed = original.current
        proposed.date = "2026-12-27"
        let subsetTerms = [HandoffOvernightChange(childID: "Everett", date: "2026-12-26", current: "Alexis", proposed: "Patrick")]
        var pending = FamilyRecord(kind: "proposal", payload: try original.proposalFields(proposed: proposed, children: selected, overnightChanges: subsetTerms))
        pending.payload["status"] = "pending"
        #expect(ScheduleRequestScope.pending(on: "2026-12-26", in: [pending], day: local, children: ["Everett"])?.id == pending.id)
        #expect(ScheduleRequestScope.pending(on: "2026-12-26", in: [pending], day: local, children: ["Julio"]) == nil)
        for child in selected {
            let overnight = FamilyRecord(kind: "proposal", payload: ["type":"exception", "status":"pending", "child":child,
                "start":"2026-12-26","end":"2026-12-26","replacement":"Patrick"])
            let expected = child == "Everett"
            #expect((ScheduleRequestScope.firstOverlap(for: pending, records: [overnight], day: local) != nil) == expected)
            #expect((ScheduleRequestScope.firstOverlap(for: overnight, records: [pending], day: local) != nil) == expected)
        }
    }

    @Test func overnightReviewRangesEndAtAGapOrAChangeOfChildrenOrCaregivers() {
        let changes = [
            ("Everett", "2026-12-25", "Alexis","Patrick"), ("Julio", "2026-12-25", "Alexis","Patrick"),
            ("Everett", "2026-12-26", "Alexis","Patrick"), ("Everett", "2026-12-27", "Alexis","Patrick"),
            ("Julio", "2026-12-27", "Patrick","Alexis"), ("Everett", "2026-12-29", "Alexis","Patrick")
        ].map { HandoffOvernightChange(childID: $0.0, date: $0.1, current: $0.2, proposed: $0.3) }
        let groups = HandoffOvernightChange.grouped(changes, day: local)
        #expect(groups.map(\.dates) == [["2026-12-25"], ["2026-12-26","2026-12-27"], ["2026-12-27"], ["2026-12-29"]])
        #expect(groups.map(\.childIDs) == [["Everett","Julio"], ["Everett"], ["Julio"], ["Everett"]])
    }

    @Test func decemberChildRotationsShareBothBoundariesAndKeepTheirExactOccurrenceReferences() throws {
        var cycle = rule(.twoTwoThree, on: "2026-11-30")
        cycle.parentA = "Patrick"
        cycle.parentB = "Alexis"
        cycle.handoffMinute = 540
        let records = try handoffChildren.map { id in
            FamilyRecord(kind: "proposal", payload: ["type": "cycle", "status": "approved",
                "child": id, "start": cycle.anchor, "cycle": try cycle.encoded()])
        }
        let timeline = CustodyTimeline(records: records, zone: local.calendar.timeZone)
        let tuesday = "2026-12-15"
        let now = try #require(local.date("2026-11-28"))
        #expect(timeline.handoffs(on: tuesday, childIDs: handoffChildren).isEmpty)
        let next = timeline.nextHandoffs(after: tuesday, childIDs: handoffChildren, including: ["Everett"], now: now)
        #expect(next.count == 1)
        let pickup = try #require(next.first)
        #expect(pickup.current.date == "2026-12-16" && pickup.current.minute == 540)
        #expect(pickup.sourceID == "Patrick" && pickup.recipientID == "Alexis" && pickup.current.actorID == "Alexis")
        #expect(pickup.childIDs == handoffChildren)
        #expect(pickup.references == Dictionary(uniqueKeysWithValues: zip(handoffChildren, records.map(\.id))))
        let stays = timeline.familyStays(on: tuesday, children: handoffChildren.map(child(named:))) { _ in nil }
        #expect(stays.count == 1)
        let boundaries = timeline.handoffs(for: try #require(stays.first), childIDs: handoffChildren)
        #expect(boundaries.map { $0.current.date } == ["2026-12-14", "2026-12-16"])
        #expect(boundaries.allSatisfy { $0.childIDs == handoffChildren && $0.isUpcoming(at: now) })
        let afterMondayPickup = local.time(on: try #require(local.date("2026-12-14")), minute: 541)
        #expect(!boundaries[0].isUpcoming(at: afterMondayPickup))
        var proposed = pickup.current
        proposed.minute = 600
        var pending = FamilyRecord(kind: "proposal", payload: try pickup.proposalFields(proposed: proposed, children: ["Julio"]))
        pending.payload["status"] = "pending"
        let refreshed = CustodyTimeline(records: records + [pending], zone: local.calendar.timeZone)
        #expect(refreshed.issue(for: pickup, proposed: proposed, children: ["Everett", "Elijah", "Julio"]) != nil)
        #expect(refreshed.issue(for: pickup, proposed: proposed, children: ["Everett", "Elijah"]) == nil)
        let request = FamilyRecord(kind: "proposal", payload: try pickup.proposalFields(proposed: proposed, children: ["Everett", "Elijah"]))
        try refreshed.validateHandoffRequest(request)
        #expect(ScheduledHandoff.references(in: request) == ["Everett": records[0].id, "Elijah": records[1].id])
    }

    @Test func groupedBoundaryUsesEffectiveTransferFieldsAcrossSeparateSetupBatches() throws {
        var records = try handoffChildren.enumerated().map { index, id in
            try novemberAgreement(child: id, batch: index < 2 ? "old-setup" : "new-setup")
        }
        for i in records.indices { records[i].payload["custodySetupMode"] = "separate" }
        var different = try #require(CustodyCycle.decode(records[0].payload))
        different.blocks.append(.init(firstParent: false, days: 5))
        records[0].payload["cycle"] = try different.encoded()
        let now = try #require(local.date("2026-11-23"))
        func next() -> [ScheduledHandoff] {
            CustodyTimeline(records: records, zone: local.calendar.timeZone)
                .nextHandoffs(after: "2026-11-26", childIDs: handoffChildren, including: Set(handoffChildren), now: now)
        }
        #expect(next().map(\.childIDs) == [handoffChildren])
        different.handoffLocation = "Library"
        records[0].payload["cycle"] = try different.encoded()
        #expect(next().map(\.childIDs) == [[handoffChildren[0]], Array(handoffChildren.dropFirst())])
        different.handoffMinute = 900
        records[0].payload["cycle"] = try different.encoded()
        #expect(next().map(\.childIDs) == [Array(handoffChildren.dropFirst())])
    }

    @Test func separatelyAcceptedChildEditsCanConvergeOnOneCompatibleHandoff() throws {
        let records = try handoffChildren.map { try novemberAgreement(child: $0, batch: nil) }
        let original = try #require(CustodyTimeline(records: records, zone: local.calendar.timeZone)
            .handoffs(on: friday, childIDs: handoffChildren).first)
        var ten = original.current
        ten.minute = 600
        let edits = try [Array(handoffChildren.prefix(2)), Array(handoffChildren.suffix(2))].enumerated().map { index, children in
            var edit = FamilyRecord(kind: "proposal", payload: try original.proposalFields(proposed: ten, children: children))
            edit.payload["status"] = "approved"
            edit.payload["baseRevision"] = String(5 + index)
            return edit
        }
        let unified = CustodyTimeline(records: records + edits, zone: local.calendar.timeZone)
        let rows = unified.handoffs(on: friday, childIDs: handoffChildren)
        #expect(rows.count == 1)
        let row = try #require(rows.first)
        #expect(row.childIDs == handoffChildren && row.current == ten)
        #expect(row.references == original.references && row.id != original.id)
        #expect(row.acceptedEdits == ["Everett": edits[0].id, "Elijah": edits[0].id,
                                     "Jordon": edits[1].id, "Julio": edits[1].id])
        #expect(unified.familyStays(on: friday, children: handoffChildren.map(child(named:))) { _ in nil }.count == 1)
        var later = ten
        later.minute = 660
        let mixed = FamilyRecord(kind: "proposal", payload: try row.proposalFields(proposed: later, children: ["Elijah", "Jordon"]))
        try unified.validateHandoffRequest(mixed)
    }

    @Test func nextHandoffsCompareRecordedInstantsAcrossChildrenInDifferentScheduleZones() throws {
        let children = ["Everett", "Elijah"]
        let now = try #require(local.date("2026-11-28"))
        var easternMinute = 540
        func next() throws -> [ScheduledHandoff] {
            let records = try children.enumerated().map { index, id in
                var cycle = rule(.weekly, on: index == 0 ? "2026-12-16" : "2026-12-17")
                cycle.zoneID = index == 0 ? "Pacific/Honolulu" : "Pacific/Kiritimati"
                cycle.initialPickupMinute = index == 0 ? 540 : easternMinute
                return FamilyRecord(kind: "proposal", payload: ["type":"cycle", "status":"approved",
                    "child":id, "start":cycle.anchor, "cycle":try cycle.encoded()])
            }
            return CustodyTimeline(records: records, zone: local.calendar.timeZone)
                .nextHandoffs(after: "2026-12-15", childIDs: children, including: Set(children), now: now)
        }
        let tied = try next()
        #expect(tied.map(\.childIDs) == [["Everett"], ["Elijah"]])
        #expect(Set(tied.compactMap(\.scheduledInstant)).count == 1)
        easternMinute = 480
        #expect(try next().map(\.childIDs) == [["Elijah"]])
    }

    @Test func nextHandoffCrossesLongUnscheduledGapsAndRespectsMovedAndUntimedTransfers() throws {
        let now = try #require(local.date("2026-11-28"))
        var agreement = try novemberAgreement(child: "Everett")
        var cycle = try #require(CustodyCycle.decode(agreement.payload))
        cycle.anchor = "2031-03-10"
        cycle.blocks = [.init(firstParent: true, days: 1)]
        cycle.handoffMinute = nil
        agreement.payload["start"] = cycle.anchor
        agreement.payload["cycle"] = try cycle.encoded()
        var records = [agreement]
        func next(after key: String = "2026-12-15", now clock: Date) -> [ScheduledHandoff] {
            CustodyTimeline(records: records, zone: local.calendar.timeZone)
                .nextHandoffs(after: key, childIDs: ["Everett"], including: ["Everett"], now: clock)
        }
        #expect(next(now: now).isEmpty)
        cycle.initialPickupMinute = 540
        cycle.handlingParentID = "Patrick"
        cycle.blocks.append(.init(firstParent: false, days: 1))
        agreement.payload["cycle"] = try cycle.encoded()
        records = [agreement]
        let original = try #require(next(now: now).first)
        #expect(original.current.date == "2031-03-10")
        let untimed = try #require(next(after: original.current.date, now: now).first)
        #expect(untimed.current.date == "2031-03-11" && untimed.current.minute == nil)
        #expect(untimed.isUpcoming(at: local.time(on: try #require(local.date(untimed.current.date)), minute: 1000)))
        let independent = FamilyRecord(kind: "proposal", payload: ["type":"pickup", "status":"approved", "child":"Everett",
            "start":"2027-01-02", "replacement":"Morgan", "pickupMinute":"540"])
        records = [independent]
        let errand = try #require(next(now: now).first)
        var moved = errand.current
        moved.date = "2027-04-03"
        var approved = FamilyRecord(kind: "proposal", payload: try errand.proposalFields(proposed: moved, children: ["Everett"]))
        approved.payload["status"] = "approved"
        records.append(approved)
        #expect(next(now: now).map { $0.current.date } == [moved.date])
        let afterMoved = local.time(on: try #require(local.date(moved.date)), minute: 541)
        #expect(next(now: afterMoved).isEmpty)
    }

    @Test func scopedTransferAndIndependentPickupAreBothVisibleAfterEditing() throws {
        let child = "Everett"
        let cycle = try novemberAgreement(child: child)
        let independent = FamilyRecord(kind: "proposal", payload: ["type": "pickup", "status": "approved",
            "child": child, "start": friday, "pickupMinute": "720", "location": "Library", "replacement": "Morgan"])
        let agreed = CustodyTimeline(records: [cycle, independent], zone: local.calendar.timeZone)
        let rows = agreed.handoffs(on: friday, childIDs: [child])
        let transfer = try #require(rows.filter { !$0.isIndependent }.first)
        var proposed = transfer.current
        proposed.minute = 600
        var request = FamilyRecord(kind: "proposal", payload: try transfer.proposalFields(proposed: proposed, children: [child]))
        try agreed.validateHandoffRequest(request)
        request.payload["status"] = "approved"
        let updated = CustodyTimeline(records: [cycle, independent, request], zone: local.calendar.timeZone)
        let date = try #require(local.date(friday))
        let daily = updated.custody(on: date, child: child)
        #expect(daily.pickupAgreement?.id == independent.id && daily.pickup?.parentID == "Morgan")
        #expect(updated.dayHandoff(on: date, child: child, custody: daily, device: nil)?.time == local.time(on: date, minute: 600))
        let stay = try #require(updated.stay(containing: date, child: child))
        let arrivals = stay.handoffs.filter { local.key($0.pickup.time) == friday }
        #expect(arrivals.map { $0.agreement?.id } == [request.id, independent.id])
        #expect(arrivals.map { $0.pickup.parentID } == ["Patrick", "Morgan"])
    }

    @Test func recordedUntimedTransferAndAnInitialPickupWithinAnUninterruptedStay() throws {
        let child = "Everett"
        var record = try novemberAgreement(child: child, driver: "Patrick")
        var cycle = try #require(CustodyCycle.decode(record.payload))
        cycle.handoffMinute = nil
        record.payload["cycle"] = try cycle.encoded()
        var timeline = CustodyTimeline(records: [record], zone: local.calendar.timeZone)
        let date = try #require(local.date(friday))
        let rows = timeline.handoffs(on: friday, childIDs: [child])
        #expect(rows.count == 1 && rows.first?.current.minute == nil)
        let stay = try #require(timeline.stay(containing: date, child: child))
        #expect(stay.handoffs.first?.hasRecordedTime == false)
        #expect(stay.handoffs.first?.pickup.parentID == "Patrick")

        // An expressly scheduled initial pickup on a new agreement can be logistical
        // when the previous night was already with the same parent.
        let previous = FamilyRecord(kind: "proposal", payload: [
            "type": "exception", "status": "approved", "child": child, "start": "2026-11-20",
            "end": "2026-11-22", "replacement": "Alexis", "baseRevision": "0"
        ])
        cycle.initialPickupMinute = 540
        cycle.handlingParentID = nil
        record.payload["cycle"] = try cycle.encoded()
        timeline = CustodyTimeline(records: [record, previous], zone: local.calendar.timeZone)
        let initial = try #require(timeline.handoffs(on: cycle.anchor, childIDs: [child]).first)
        var proposed = initial.current
        proposed.date = "2026-11-24"
        #expect(timeline.issue(for: initial, proposed: proposed, children: [child]) == nil)
    }

    @Test func dateMovesPreserveWallTimeAndRejectASpringForwardGap() throws {
        let child = "Everett"
        let errand = FamilyRecord(kind: "proposal", payload: ["type": "pickup", "status": "approved",
            "child": child, "start": "2026-03-07", "pickupMinute": "150", "replacement": "Patrick"])
        let timeline = CustodyTimeline(records: [errand], zone: local.calendar.timeZone)
        let row = try #require(timeline.handoffs(on: "2026-03-07", childIDs: [child]).first)
        var proposed = row.current
        proposed.date = "2026-03-08"
        #expect(timeline.issue(for: row, proposed: proposed, children: [child]) ==
                .unavailable("This time does not occur on the proposed date. Choose another time."))
        proposed.minute = 210
        #expect(timeline.issue(for: row, proposed: proposed, children: [child]) == nil)
        proposed.date = "2026-11-01"
        proposed.minute = 90
        #expect(timeline.issue(for: row, proposed: proposed, children: [child]) == nil)
        var historical = errand
        historical.payload["start"] = "2026-03-08"
        let oldTimeline = CustodyTimeline(records: [historical], zone: local.calendar.timeZone)
        let old = try #require(oldTimeline.handoffs(on: "2026-03-08", childIDs: [child]).first)
        #expect(old.current.minute == 150)
        var relocated = old.current
        relocated.location = "Library"
        #expect(oldTimeline.issue(for: old, proposed: relocated, children: [child]) == nil)
    }

    @Test func requestHistoryUsesResolutionMonthAndDistinctProposalIDs() throws {
        var original = FamilyRecord(kind: "proposal", payload: ["status": "pending", "type": "swap", "child": "everett",
                                                                 "start": "2026-11-28", "returnNight": "2026-12-04"])
        original.revision = 1
        var resolved = original
        resolved.revision = 2
        resolved.resolvedAt = try Date("2026-12-01T04:30:00Z", strategy: .iso8601) // Nov 30 in Chicago.
        resolved.payload["status"] = "withdrawn"
        var sameTerms = resolved
        sameTerms.id = "independent-request"
        sameTerms.resolvedAt = resolved.resolvedAt?.addingTimeInterval(60)
        var nextMonth = resolved
        nextMonth.id = "next-month"
        nextMonth.resolvedAt = try Date("2026-12-01T07:00:00Z", strategy: .iso8601)
        var oldReceipt = resolved
        oldReceipt.id = "legacy"
        oldReceipt.resolvedAt = nil
        oldReceipt.payload["submittedAt"] = "2026-11-28T18:00:00Z"
        oldReceipt.createdAt = try #require(local.date("2026-11-28"))
        let months = ScheduleRequestHistory.months(in: [original, oldReceipt, sameTerms, nextMonth, resolved, resolved],
                                                   filters: .init(), day: local)
        #expect(months.map(\.id) == ["2026-12", "2026-11", "undated"])
        #expect(months.map(\.count) == [1, 2, 1])
        let november = try #require(months.first { $0.id == "2026-11" })
        #expect(november.days.map(\.id) == ["2026-11-30"])
        #expect(november.days.first?.records.map(\.id) == [sameTerms.id, resolved.id])
        let undated = try #require(months.first { $0.id == "undated" }?.days.first)
        #expect(undated.date == nil)
    }

    @Test func requestResolutionTimestampRoundTripsInWireAndCacheRecords() throws {
        var wire: [String: Any] = ["id": "receipt", "family_id": "family", "author": "patrick", "kind": "proposal",
                                   "revision": 2, "recipients": [], "created_at": "2026-09-15T17:00:00+00:00",
                                   "payload": ["status": "withdrawn", "submittedAt": "2026-09-15T17:00:00Z"]]
        let decoder = JSONDecoder.familyDecoder()
        let legacy = try decoder.decode(FamilyRecord.self, from: JSONSerialization.data(withJSONObject: wire))
        #expect(legacy.resolvedAt == nil)
        wire["resolved_at"] = "2026-12-01T04:30:00.123456+00:00"
        let response = try decoder.decode(FamilyRecord.self, from: JSONSerialization.data(withJSONObject: wire))
        let decision = try #require(response.resolvedAt)
        #expect(local.key(decision) == "2026-11-30")
        #expect(try JSONDecoder().decode(FamilyRecord.self, from: JSONEncoder().encode(response)) == response)
    }

    @Test func requestHistoryIntersectsOutcomeTypeAndEachParticipatingChild() throws {
        var family = FamilyRecord(kind: "proposal", payload: ["status": "approved", "type": "swap",
            "child": "elijah", "childIDs": #"["elijah","everett","jordon","julio"]"#])
        let resolvedDate: Date = try #require(local.date("2026-11-25"))
        family.resolvedAt = resolvedDate
        var own = FamilyRecord(kind: "proposal", payload: ["status": "approved", "type": "cycle", "child": "everett"])
        own.resolvedAt = family.resolvedAt
        var another = own
        another.id = "another-child"
        another.payload["child"] = "julio"
        var pending = family
        pending.id = "pending"
        pending.payload["status"] = "pending"
        pending.resolvedAt = nil
        let records = [family, own, another, pending]
        func matchingIDs(_ filters: ScheduleHistoryFilters) -> Set<String> {
            Set(ScheduleRequestHistory.months(in: records, filters: filters, day: local)
                .flatMap(\.days).flatMap(\.records).map(\.id))
        }
        let child = ScheduleHistoryFilters(outcome: .accepted, childID: "everett")
        #expect(child.activeCount == 2)
        #expect(matchingIDs(child) == [family.id, own.id])
        #expect(matchingIDs(.init(outcome: .accepted, type: .swap, childID: "everett")) == [family.id])
        #expect(matchingIDs(.init(outcome: .withdrawn, type: .swap, childID: "everett")).isEmpty)
        #expect(matchingIDs(.init()) == [family.id, own.id, another.id])
    }

    @Test(arguments: ["2026-03-07", "2026-10-31"])
    func eventRangeCountsLocalDatesAcrossDaylightSaving(_ firstKey: String) throws {
        let first = try #require(local.date(firstKey))
        let last = local.adding(2, to: first)
        var selection = EventDateSelection(start: first, end: last, day: local, active: .end)
        #expect(selection.dayCount == 3)
        let initialRange = selection.range
        let rejected = selection.select(local.adding(-1, to: first))
        #expect(!rejected)
        #expect(selection.range == initialRange)

        selection.active = .start
        let later = local.adding(1, to: last)
        let movedStart = selection.select(later)
        #expect(movedStart)
        #expect(selection.range == later...later)
        #expect(selection.active == .end)
        #expect(selection.dayCount == 1)
    }

    private func child(named name: String) -> CustodySetupChild {
        var record = FamilyRecord(kind: "child", payload: ["firstName": name])
        record.id = name
        return CustodySetupChild(record)
    }

    private func rule(_ pattern: CustodyPattern, on start: String = "2026-03-02") -> CustodyCycle {
        CustodyCycle(pattern: pattern, anchor: start, zoneID: local.calendar.timeZone.identifier, parentA: "A", parentB: "B",
                    startsWithA: true, alternateChoiceA: false,
                    blocks: [CustodyBlock(firstParent: true, days: 1), CustodyBlock(firstParent: false, days: 3)], handoffMinute: nil)
    }
    private func holders(_ cycle: CustodyCycle, count: Int) -> [String?] {
        let start = local.date(cycle.anchor)!
        return (0..<count).map { cycle.holder(on: local.adding($0, to: start)) }
    }
    @Test func twoTwoThreeFromMondayAndSaturday() {
        #expect(holders(rule(.twoTwoThree), count: 14) == ["A","A","B","B","A","A","A","B","B","A","A","B","B","B"])
        let saturday = rule(.twoTwoThree, on: "2026-03-07")
        #expect(saturday.holder(on: local.date("2026-03-06")!) == nil)
        #expect(holders(saturday, count: 5) == ["A","A","B","B","A"])
    }
    @Test func finalPreviewRowEndsAtTheLastStayOfTheFirstCycle() throws {
        let weekly = rule(.weekly, on: "2026-11-26")
        #expect(weekly.previewIntervals.map { local.key($0.end) } == ["2026-12-02", "2026-12-09"])
        var custom = rule(.custom, on: "2026-11-26")
        custom.blocks = [CustodyBlock(firstParent: true, days: 2), CustodyBlock(firstParent: false, days: 3),
                         CustodyBlock(firstParent: true, days: 1)]
        #expect(custom.previewIntervals.map(\.holder) == ["A", "B", "A"])
        #expect(custom.previewIntervals.last.map { local.key($0.end) } == "2026-12-01")
        for cycle in [weekly, custom] {
            let grid = CalendarMonth(rotation: cycle, children: [])
            let lastListedNight = try #require(cycle.previewIntervals.last).end
            let lastWeek = try #require(grid.weeks.last)
            let lastColumn = local.calendar.component(.weekday, from: lastListedNight) - 1
            #expect(lastWeek.days[lastColumn]?.date == lastListedNight)
            #expect(lastWeek.days.dropFirst(lastColumn + 1).allSatisfy { $0 == nil })
        }
    }
    @Test func midweekSetupPreviewMatchesTheSavedAndApprovedCalendar() throws {
        let scope = UUID().uuidString
        defer { CalendarDraftVault.eraseSession(for: scope) }
        let draft = ScheduleDraft(dateKey: "2026-11-25", zoneID: local.calendar.timeZone.identifier, childID: "c")
        let preview = draft.cycle(parent: "you", coParent: "alexis").previewIntervals
        #expect(preview.map { local.key($0.start) } == [
            "2026-11-25", "2026-11-27", "2026-11-29", "2026-12-02", "2026-12-04", "2026-12-06"
        ])
        #expect(preview.map { local.key($0.end) } == [
            "2026-11-26", "2026-11-28", "2026-12-01", "2026-12-03", "2026-12-05", "2026-12-08"
        ])
        #expect(preview.map(\.holder) == ["you", "alexis", "you", "alexis", "you", "alexis"])

        try CalendarDraftVault.updateApplied([draft], for: scope)
        let saved = try #require(CalendarDraftVault.applied(for: scope)["c"]).cycle(parent: "you", coParent: "alexis")
        let agreed = FamilyRecord(kind: "proposal", payload: ["type": "cycle", "status": "approved", "child": "c",
                                                               "start": draft.dateKey, "baseRevision": "0", "cycle": try saved.encoded()])
        let timeline = CustodyTimeline(records: [agreed], zone: local.calendar.timeZone)
        for interval in preview {
            var date = interval.start
            while date <= interval.end {
                for night in [date, local.adding(14, to: date)] {
                    #expect(saved.custody(on: night).holder == interval.holder)
                    #expect(timeline.custody(on: night, child: "c").holder == interval.holder)
                }
                date = local.adding(1, to: date)
            }
        }
    }

    @Test func existingMidweekSchedulesAndDraftsPreserveTheirWeekdayPhase() throws {
        let stored = rule(.twoTwoThree, on: "2026-11-25")
        let payload = ["cycle": try stored.encoded()]
        #expect(payload["cycle"]?.contains("startsAtFirstBlock") == false)
        let agreed = try #require(CustodyCycle.decode(payload))
        let draft = ScheduleDraft(cycle: agreed, parentID: "A", childID: "c")
        let oldJSON = try JSONEncoder().encode(draft)
        let restored = try JSONDecoder().decode(ScheduleDraft.self, from: oldJSON)
        let legacyOwners: [String?] = ["A","A","B","B","B","A","A","B","B","A","A","A","B","B"]
        #expect(holders(agreed, count: 14) == legacyOwners)
        let receipt = AcceptedScheduleDates(cycle: agreed, childIDs: ["child"])
        #expect(receipt.nights.map { $0.assignments.first?.parentID } == legacyOwners)
        #expect(holders(restored.cycle(parent: "A", coParent: "B"), count: 14) == legacyOwners)
        #expect(holders(ScheduleDraft(cycle: agreed, parentID: "B", childID: "c").cycle(parent: "B", coParent: "A"),
                        count: 14) == legacyOwners)
        var newPattern = restored
        newPattern.pattern = .weekly
        newPattern.pattern = .twoTwoThree
        #expect(holders(newPattern.cycle(parent: "A", coParent: "B"), count: 7) == ["A","A","B","B","A","A","A"])

        let monday = ScheduleDraft(dateKey: "2026-11-23", zoneID: local.calendar.timeZone.identifier)
        let wednesday = try #require(local.date("2026-11-25"))
        #expect(monday.cycle(parent: "A", coParent: "B").holder(on: wednesday) == "B")
    }
    @Test func fixedWeekdayPairsAndAlternatingWeekends() {
        let cycle = rule(.twoTwoFiveFive)
        #expect(holders(cycle, count: 14) == ["A","A","B","B","B","B","B","A","A","B","B","A","A","A"])
        let saturday = rule(.twoTwoFiveFive, on: "2026-03-07")
        #expect(holders(saturday, count: 8) == ["A","A","B","B","A","A","B","B"])
    }
    @Test func weeklyAndCustomCycles() {
        #expect(holders(rule(.weekly), count: 15) == Array(repeating:"A", count:7) + Array(repeating:"B", count:7) + ["A"])
        #expect(holders(rule(.custom), count: 8) == ["A","B","B","B","A","B","B","B"])
    }

    @Test func setupCommitsByStableChildIDAndRejectsPartialFamilyWrites() throws {
        let scope = UUID().uuidString
        defer { CalendarDraftVault.eraseSession(for: scope) }
        let base = ScheduleDraft(dateKey: "2026-11-30", zoneID: local.calendar.timeZone.identifier)
        var everett = base
        everett.childID = "first"
        everett.childName = "Alex"
        var avery = base
        avery.childID = "second"
        avery.childName = "Alex"
        avery.pattern = .weekly
        avery.startsWithA = false
        var riley = everett
        riley.childID = "third"
        riley.timed = true
        riley.handoffMinute = 8 * 60

        let initial = [everett, avery, riley]
        try CalendarDraftVault.updateApplied(initial, for: scope)
        try CalendarDraftVault.updateApplied(Array(initial.reversed()), for: scope)
        let saved = try CalendarDraftVault.applied(for: scope)
        #expect(saved.count == 3)
        #expect(saved[everett.childID] == everett && saved[avery.childID] == avery && saved[riley.childID] == riley)
        let firstNight = try #require(local.date(base.dateKey))
        let fourNightsLater = local.adding(4, to: firstNight)
        for plan in initial {
            let expected = plan.cycle(parent: "a", coParent: "b")
            let actual = try #require(saved[plan.childID]?.cycle(parent: "a", coParent: "b"))
            #expect(actual.previewIntervals.map(\.holder) == expected.previewIntervals.map(\.holder))
            for date in [firstNight, fourNightsLater] {
                let night = actual.custody(on: date)
                #expect((night.incoming ?? night.holder) == expected.holder(on: date))
                #expect(night.handoff == expected.handoff(on: date))
            }
        }
        everett.pattern = .weekly
        avery.dateKey = "2026-02-30"
        #expect(throws: WeekError.self) { try CalendarDraftVault.updateApplied([everett, avery], for: scope) }
        #expect(throws: WeekError.self) { try CalendarDraftVault.updateApplied([everett, everett], for: scope) }
        #expect(try CalendarDraftVault.applied(for: scope) == saved)
    }

    @Test func unfinishedEditsAndAppliedSchedulesStaySeparateByChildAndSession() throws {
        let scope = UUID().uuidString, otherScope = UUID().uuidString
        defer { CalendarDraftVault.eraseSession(for: scope); CalendarDraftVault.eraseSession(for: otherScope) }
        var draft = ScheduleDraft(dateKey: "2026-03-02", zoneID: local.calendar.timeZone.identifier)
        draft.childID = "one"
        draft.childName = "Sam"
        try CalendarDraftVault.save(draft, for: scope)
        #expect(try CalendarDraftVault.applied(for: scope).isEmpty)
        try CalendarDraftVault.apply(draft, for: scope)
        #expect(CalendarDraftVault.load(for: scope) == nil)
        var second = draft
        second.childID = "two"
        second.childName = "Lee"
        second.pattern = .weekly
        try CalendarDraftVault.apply(second, for: scope)
        #expect(try CalendarDraftVault.applied(for: scope) == ["one": draft, "two": second])
        #expect(try CalendarDraftVault.applied(for: otherScope).isEmpty)
        try CalendarDraftVault.save(second, for: scope)
        #expect(try CalendarDraftVault.applied(for: scope)["one"] == draft)
        CalendarDraftVault.eraseSession(for: scope)
        #expect(try CalendarDraftVault.applied(for: scope).isEmpty)
    }

    @Test func privateHandoffCarriesNeitherApprovalNorExportAuthority() throws {
        var privatePlan = ScheduleDraft(dateKey: "2026-03-02", zoneID: local.calendar.timeZone.identifier)
        privatePlan.timed = true
        let day = try #require(local.date("2026-03-04"))
        let result = privatePlan.cycle(parent: "me", coParent: "other").custody(on: day)
        #expect(result.holder == "me" && result.incoming == "other")
        #expect(result.handoff == local.time(on: day, minute: 1020))
        #expect(result.schedule == nil)
        #expect(CustodyTimeline(records: [], zone: local.calendar.timeZone).custody(on: day, child: "child").holder == nil)
    }

    @Test func firstNightAndExplicitPickupAreIndependentOfRecurringTransfers() throws {
        let start = try #require(local.date("2026-11-25"))
        let nextStay = local.adding(2, to: start)
        var draft = ScheduleDraft(dateKey: local.key(start), zoneID: local.calendar.timeZone.identifier)
        func check(_ draft: ScheduleDraft) throws {
            let rule = draft.cycle(parent: "you", coParent: "alexis")
            let record = FamilyRecord(kind: "proposal", payload: ["status": "approved", "child": "c", "type": "cycle",
                "start": rule.anchor, "cycle": try rule.encoded(), "baseRevision": "0"])
            let timeline = CustodyTimeline(records: [record], zone: local.calendar.timeZone)
            let pickup = draft.initialPickupMinute.map { local.time(on: start, minute: $0) }
            for first in [rule.custody(on: start), timeline.custody(on: start, child: "c")] {
                #expect(first.holder == "you")
                #expect(first.incoming == nil && first.handoff == nil)
                #expect(first.initialPickup == pickup)
            }
            for second in [rule.custody(on: nextStay), timeline.custody(on: nextStay, child: "c")] {
                #expect(second.initialPickup == nil)
                #expect((second.incoming ?? second.holder) == "alexis")
                #expect(second.handoff == (draft.timed ? local.time(on: nextStay, minute: draft.handoffMinute) : nil))
                if draft.timed { #expect(second.holder == "you" && second.incoming == "alexis") }
            }
            #expect(timeline.custody(on: local.adding(1, to: start), child: "c").handoff == nil)
            #expect(timeline.custody(on: local.adding(14, to: start), child: "c").initialPickup == nil)
            let stored = try #require(CustodyCycle.decode(record.payload))
            #expect(ScheduleDraft(cycle: stored, parentID: "alexis", childID: "c").initialPickupMinute == draft.initialPickupMinute)
        }
        try check(draft)
        draft.timed = true
        draft.handoffMinute = 540
        try check(draft)
        draft.initialPickupMinute = 480
        try check(draft)
        draft.timed = false
        draft.initialPickupMinute = 0
        try check(draft)
        draft.initialPickupMinute = 1440
        #expect(!draft.isValidForSetup)
    }

    @Test func knownPriorAgreementCanEstablishARealTransferOnARevisedStartDate() throws {
        let start = try #require(local.date("2026-11-25"))
        var replacement = ScheduleDraft(dateKey: local.key(start), zoneID: local.calendar.timeZone.identifier,
                                        timed: true, handoffMinute: 540)
        let previous = FamilyRecord(kind: "proposal", payload: ["type": "exception", "status": "approved", "child": "c",
            "start": "2026-11-23", "end": "2026-11-24", "baseRevision": "0", "replacement": "alexis"])
        for pickup in [nil, 480] as [Int?] {
            replacement.initialPickupMinute = pickup
            let rule = replacement.cycle(parent: "you", coParent: "alexis")
            let next = FamilyRecord(kind: "proposal", payload: ["type": "cycle", "status": "approved", "child": "c",
                "start": rule.anchor, "baseRevision": "1", "cycle": try rule.encoded()])
            let day = CustodyTimeline(records: [previous, next], zone: local.calendar.timeZone).custody(on: start, child: "c")
            #expect(day.holder == "alexis" && day.incoming == "you")
            #expect(day.initialPickup == pickup.map { local.time(on: start, minute: $0) })
            #expect(day.handoff == local.time(on: start, minute: pickup ?? 540))
        }
    }
    @Test func anOvernightRotationWithoutAPickupCannotIdentifyACollector() throws {
        let cycle = rule(.weekly)
        let record = FamilyRecord(kind: "proposal", payload: ["type": "cycle", "status": "approved", "child": "c",
            "start": cycle.anchor, "cycle": try cycle.encoded()])
        let timeline = CustodyTimeline(records: [record], zone: local.calendar.timeZone)
        let start = try #require(local.date(cycle.anchor))
        func handoff(_ offset: Int) -> DayStayHandoff? {
            let date = local.adding(offset, to: start)
            return timeline.dayHandoff(on: date, child: "c", custody: timeline.custody(on: date, child: "c"), device: nil)
        }
        #expect(handoff(0) == nil)
        #expect(handoff(6) == nil)
        #expect(handoff(7) == nil)
    }

    @Test func confirmedHandoffsUseTheRecordedPickupAndBothEndsOfTheExchange() throws {
        var cycle = rule(.weekly)
        cycle.handoffMinute = 540
        cycle.initialPickupMinute = 480
        cycle.handoffLocation = "Front entrance"
        let record = FamilyRecord(kind: "proposal", payload: ["type": "cycle", "status": "approved", "child": "c",
            "start": cycle.anchor, "cycle": try cycle.encoded()])
        let timeline = CustodyTimeline(records: [record], zone: local.calendar.timeZone)
        let start = try #require(local.date(cycle.anchor))
        for (offset, source, recipient, minute) in [(0, nil, "A", 480), (7, "A", "B", 540), (14, "B", "A", 540)] {
            let date = local.adding(offset, to: start)
            let custody = timeline.custody(on: date, child: "c")
            let handoff = try #require(timeline.dayHandoff(on: date, child: "c", custody: custody, device: nil))
            #expect(handoff.sourceID == source)
            #expect(handoff.recipientID == recipient)
            #expect(handoff.collectorID == custody.pickup?.parentID)
            #expect(handoff.time == local.time(on: date, minute: minute))
            #expect(handoff.location == custody.pickup?.location)
        }
    }

    @Test func anUntimedPickupNamesItsCollectorWithoutSubstitutingTheRecipient() {
        let handoff = DayStayHandoff(sourceID: "A", recipientID: "B", collectorID: "C",
                                    time: nil, location: nil, zone: local.calendar.timeZone)
        let copy = handoff.pickupText(collector: "Taylor", source: "Alexis", recipient: "Patrick", audience: "Everett", day: local)
        #expect(copy.heading == "Taylor picks up")
        #expect(copy.announcement == "Taylor picks up Everett from Alexis for Patrick.")
    }

    @Test func dayHandoffsScopeSameNightStaysBySourceTimeAndPickupProvenance() throws {
        let children = ["Everett", "Elijah", "Lee", "Sam", "Julio"].map(child(named:))
        let records = try children.map { child in
            var cycle = rule(.weekly)
            if child.firstName == "Lee" { cycle.parentA = "C" }
            cycle.handoffMinute = child.firstName == "Sam" ? 570 : 540
            return FamilyRecord(kind: "proposal", payload: ["type": "cycle", "status": "approved", "child": child.id,
                "start": cycle.anchor, "cycle": try cycle.encoded()])
        }
        let date = try #require(local.date("2026-03-09"))
        // Julio's separate pickup deliberately names the same adult, date and time.
        let errand = FamilyRecord(kind: "proposal", payload: ["type": "pickup", "status": "approved",
            "child": children[4].id, "start": local.key(date), "replacement": "B", "pickupMinute": "540"])
        let timeline = CustodyTimeline(records: records + [errand], zone: local.calendar.timeZone)
        let stays = timeline.familyStays(on: local.key(date), children: children) { _ in nil }
        #expect(stays.map(\.children) == [Array(children.prefix(2)), [children[2]], [children[3]], [children[4]]])
        #expect(stays.map { $0.dayHandoff?.sourceID } == ["A", "C", "A", nil])
        #expect(stays.map { $0.dayHandoff?.time } == [local.time(on: date, minute: 540), local.time(on: date, minute: 540),
                                                      local.time(on: date, minute: 570), nil])
        for stay in stays {
            #expect(stay.pickups.allSatisfy { $0.childIDs == stay.children.map(\.id) })
        }
        let filtered = timeline.familyStays(on: local.key(date), children: [children[1]]) { _ in nil }
        #expect(filtered.first?.children == [children[1]])
        #expect(filtered.first?.dayHandoff == stays.first?.dayHandoff)
    }

    @Test(arguments: ["B", "other-adult"])
    func independentPickupOnATransitionKeepsItsOwnRow(collector: String) throws {
        var cycle = rule(.weekly)
        cycle.handoffMinute = 540
        let start = try #require(local.date(cycle.anchor))
        let transition = local.adding(7, to: start)
        let rotation = FamilyRecord(kind: "proposal", payload: ["type": "cycle", "status": "approved", "child": "c",
            "start": cycle.anchor, "cycle": try cycle.encoded()])
        let errand = FamilyRecord(kind: "proposal", payload: ["type": "pickup", "status": "approved", "child": "c",
            "start": local.key(transition), "pickupMinute": "540", "replacement": collector, "location": "School office"])
        let timeline = CustodyTimeline(records: [rotation, errand], zone: local.calendar.timeZone)
        let custody = timeline.custody(on: transition, child: "c")
        #expect(custody.pickup?.parentID == collector)
        #expect(timeline.dayHandoff(on: transition, child: "c", custody: custody, device: nil) == nil)
    }

    @Test func independentPickupsWithIdenticalDetailsKeepTheirRecordedChildGroups() throws {
        let children = ["Everett", "Elijah", "Julio"].map(child(named:))
        let date = try #require(local.date("2026-03-04"))
        let records = try [[children[0], children[1]], [children[2]]].map { group in
            FamilyRecord(kind: "proposal", payload: ["type": "pickup", "status": "approved",
                "child": group[0].id, "childIDs": String(decoding: try JSONEncoder().encode(group.map(\.id)), as: UTF8.self),
                "start": local.key(date), "replacement": "B", "pickupMinute": "540", "location": "Library"])
        }
        let timeline = CustodyTimeline(records: records, zone: local.calendar.timeZone)
        let groups = try children.map { child in
            try #require(DayPickupGroup(timeline.custody(on: date, child: child.id)))
        }
        #expect(groups.map(\.pickup).allSatisfy { $0 == groups[0].pickup })
        #expect(groups[0] == groups[1])
        #expect(groups[0] != groups[2])
    }

    @Test func concurrentApprovedSwapsKeepTheirIncomingAndOutgoingChildGroups() throws {
        let children = ["Everett", "Elijah", "Julio"].map(child(named:))
        var cycle = rule(.weekly)
        cycle.handoffMinute = 540
        let rotations = try children.map { child in
            FamilyRecord(kind: "proposal", payload: ["type": "cycle", "status": "approved",
                "child": child.id, "start": cycle.anchor, "cycle": try cycle.encoded()])
        }
        let participants = [[children[0], children[1]], [children[2]]]
        let swaps = try participants.map { group in
            FamilyRecord(kind: "proposal", payload: ["type": "swap", "status": "approved", "baseRevision": "2",
                "child": group[0].id, "childIDs": String(decoding: try JSONEncoder().encode(group.map(\.id)), as: UTF8.self),
                "start": "2026-03-04", "returnNight": "2026-03-10", "replacement": "B", "returnReplacement": "A"])
        }
        let timeline = CustodyTimeline(records: rotations + swaps, zone: local.calendar.timeZone)
        for date in ["2026-03-04", "2026-03-05"] {
            let stays = timeline.familyStays(on: date, children: children) { _ in nil }
            #expect(stays.map(\.children) == participants)
            #expect(stays.allSatisfy { $0.dayHandoff != nil })
        }
    }

    @Test func civilTimesAcrossDaylightSaving() {
        let spring = local.date("2026-03-08")!
        let fall = local.date("2026-11-01")!
        let springHandoff = local.time(on: spring, minute: 150)
        let fallHandoff = local.time(on: fall, minute: 90)
        #expect(local.calendar.component(.hour, from:springHandoff) == 3)
        #expect(local.calendar.component(.minute, from:springHandoff) == 0)
        #expect(local.calendar.timeZone.secondsFromGMT(for:fallHandoff) == -5 * 3600)
        #expect(local.adding(1, to:spring).timeIntervalSince(spring) == 23 * 3600)
        #expect(local.adding(1, to:fall).timeIntervalSince(fall) == 25 * 3600)
    }

    @Test func agreedNineAMHandoffKeepsFamilyWallTimeAcrossBothDSTChanges() throws {
        var cycle = rule(.weekly, on: "2026-02-22")
        cycle.handoffMinute = 9 * 60
        let record = FamilyRecord(kind: "proposal", payload: [
            "type": "cycle", "status": "approved", "child": "kid", "start": cycle.anchor, "cycle": try cycle.encoded()
        ])
        let timeline = CustodyTimeline(records: [record], zone: local.calendar.timeZone)
        let utc = FamilyDay(zone: .gmt)

        for (key, utcHour) in [("2026-03-01", 15), ("2026-03-08", 14), ("2026-03-15", 14),
                               ("2026-10-25", 14), ("2026-11-01", 15), ("2026-11-08", 15)] {
            let date = try #require(local.date(key))
            let handoff = try #require(timeline.custody(on: date, child: "kid").handoff)
            #expect(local.key(handoff) == key)
            #expect(local.calendar.component(.hour, from: handoff) == 9)
            #expect(local.calendar.component(.minute, from: handoff) == 0)
            #expect(utc.calendar.component(.hour, from: handoff) == utcHour)
        }
    }

    @Test func travelingParentSeesTheAgreedOvernightOnItsFamilyDate() throws {
        let rotation = try monthRotation(exchangingOn: "2026-11-03", minute: 540)
        let replacement = FamilyRecord(kind: "proposal", payload: [
            "type": "exception", "status": "approved", "child": "Everett", "start": "2026-11-01",
            "end": "2026-11-01", "baseRevision": "1", "replacement": "Patrick"
        ])
        let records = [rotation, replacement]
        let timeline = CustodyTimeline(records: records, zone: local.calendar.timeZone)
        let honolulu = FamilyDay(zone: try #require(TimeZone(identifier: "Pacific/Honolulu")))
        let chicagoOpening = local.time(on: try #require(local.date("2026-11-01")), minute: 30)
        let travelingOpening = honolulu.time(on: try #require(honolulu.date("2026-10-31")), minute: 19 * 60 + 30)
        #expect(chicagoOpening == travelingOpening)

        for opening in [chicagoOpening, travelingOpening] {
            let month = CalendarMonth(containing: opening, day: local, children: [child(named: "Everett")],
                                      records: records, filter: "All") { id, date in
                timeline.monthCustody(on: local.key(date), child: id)
            }
            let days = month.weeks.flatMap(\.days).compactMap { $0 }
            let overnight = try #require(days.first { $0.key == "2026-11-01" })
            #expect(overnight.overnightOwner == "Patrick")
            #expect(timeline.monthCustody(on: "2026-10-31", child: "Everett").overnightOwner == "Alexis")
        }
    }

    @Test func stayStripShowsOnlyTheSharedOvernightsBeforeTheDepartureHandoff() throws {
        var shared = rule(.twoTwoThree, on: "2026-11-28")
        shared.startsAtFirstBlock = true
        shared.parentA = "Patrick"
        shared.parentB = "Alexis"
        shared.handoffMinute = 540
        var separate = shared
        separate.startsWithA = false
        let roster = ["Everett", "Elijah", "Jordon"].map(child(named:))
        let timeline = CustodyTimeline(records: [], zone: local.calendar.timeZone)
        let stays = timeline.familyStays(on: "2026-12-03", children: roster) { id in
            id == "Jordon" ? separate : shared
        }
        let stay = try #require(stays.first { $0.stay.parentID == "Patrick" })
        #expect(stay.children.map(\.id) == ["Everett", "Elijah"])
        let departure = try #require(stay.pickups.first { local.key($0.pickup.time) == "2026-12-05" })
        #expect(local.calendar.component(.hour, from: departure.pickup.time) == 9)
        #expect(departure.childIDs == ["Everett", "Elijah"])

        let calendar = CalendarMonth(stay: stay)
        #expect(calendar.weeks.count == 1)
        #expect(calendar.stayMonthHeading(day: local, locale: Locale(identifier: "en_US")) == "December 2026")
        let days = try #require(calendar.weeks.first).days.compactMap { $0 }
        #expect(days.map(\.key) == ["2026-11-29", "2026-11-30", "2026-12-01", "2026-12-02",
                                    "2026-12-03", "2026-12-04", "2026-12-05"])
        let highlighted = days.filter { $0.sharedBand != nil }
        #expect(highlighted.map(\.key) == ["2026-12-02", "2026-12-03", "2026-12-04"])
        #expect(highlighted.allSatisfy { $0.sharedBand == .init(leadingOwner: "Patrick", trailingOwner: "Patrick") })
        #expect(highlighted.allSatisfy { $0.nights.map(\.childID) == ["Everett", "Elijah"] })
    }

    @Test func stayStripAlignsSingleCrossWeekAndCrossYearStays() throws {
        let timeline = CustodyTimeline(records: [], zone: local.calendar.timeZone)
        let roster = [child(named: "Everett")]
        for (anchor, nights, sundayRows, headings) in [
            ("2026-12-01", ["2026-12-01"], ["2026-11-29"], ["December", "2026"]),
            ("2026-12-05", ["2026-12-05", "2026-12-06"], ["2026-11-29", "2026-12-06"], ["December", "2026"]),
            ("2026-12-31", ["2026-12-31", "2027-01-01", "2027-01-02"], ["2026-12-27"], ["Dec", "2026", "Jan", "2027"]),
            ("2027-03-13", ["2027-03-13", "2027-03-14"], ["2027-03-07", "2027-03-14"], ["March", "2027"])
        ] {
            var cycle = rule(.custom, on: anchor)
            cycle.blocks = [.init(firstParent: true, days: nights.count), .init(firstParent: false, days: 2)]
            let stay = try #require(timeline.familyStays(on: anchor, children: roster) { _ in cycle }.first)
            let calendar = CalendarMonth(stay: stay)
            #expect(calendar.weeks.map { local.key($0.id) } == sundayRows)
            #expect(calendar.weeks.allSatisfy { $0.days.compactMap { $0?.date }.count == 7 })
            let days = calendar.weeks.flatMap(\.days).compactMap { $0 }
            #expect(days.filter { $0.sharedBand != nil }.map(\.key) == nights)
            let heading = calendar.stayMonthHeading(day: local, locale: Locale(identifier: "en_US"))
            #expect(headings.allSatisfy { heading.contains($0) })
        }
    }

    @Test func stayUsesTheSelectedChildsEffectiveOvernightsAcrossCalendarRows() throws {
        var cycle = rule(.custom, on: "2026-11-01")
        cycle.blocks = [3, 8, 7, 3, 3, 4, 2].enumerated().map {
            CustodyBlock(firstParent: $0.offset.isMultiple(of: 2), days: $0.element)
        }
        let base = FamilyRecord(kind: "proposal", payload: ["type": "cycle", "status": "approved", "child": "everett",
            "start": cycle.anchor, "cycle": try cycle.encoded(), "baseRevision": "0"])
        var exception = FamilyRecord(kind: "proposal", payload: ["type": "exception", "status": "pending", "child": "everett",
            "start": "2026-11-10", "end": "2026-11-12", "replacement": "A", "baseRevision": "1"])
        let date = try #require(local.date("2026-11-04"))
        let agreed = CustodyTimeline(records: [exception, base], zone: local.calendar.timeZone)
        let stay = try #require(agreed.stay(containing: date, child: "everett"))
        #expect(stay.parentID == "B" && stay.start == date && stay.end == local.date("2026-11-11"))
        #expect(stay.pickups.isEmpty)
        #expect(agreed.stay(containing: date, child: "avery") == nil)
        #expect(agreed.stay(containing: local.adding(-4, to: date), child: "everett") == nil)
        let joined = try #require(agreed.stay(containing: local.date("2026-12-01")!, child: "everett"))
        #expect(joined.start == local.date("2026-11-29") && joined.end == local.date("2026-12-03"))

        exception.payload["status"] = "approved"
        let adjusted = CustodyTimeline(records: [base, exception], zone: local.calendar.timeZone)
        #expect(adjusted.stay(containing: date, child: "everett")?.end == local.date("2026-11-09"))
        let extended = try #require(adjusted.stay(containing: local.date("2026-11-11")!, child: "everett"))
        #expect(extended.parentID == "A" && extended.start == local.date("2026-11-10") && extended.end == local.date("2026-11-18"))
    }

    @Test func stayPickupsMatchDayPickupsAndRespectRecordedTimesAndLocations() throws {
        let start = try #require(local.date("2026-03-07"))
        var cycle = rule(.weekly, on: local.key(start))
        cycle.handoffMinute = 9 * 60
        cycle.handoffLocation = "School office"
        cycle.initialPickupMinute = 8 * 60
        cycle.initialPickupLocation = " Front entrance "
        let timeline = CustodyTimeline(records: [], zone: local.calendar.timeZone)
        let stay = try #require(timeline.stay(containing: local.adding(3, to: start), child: "c", device: cycle))
        let exit = local.adding(7, to: start)
        let arrival = try #require(timeline.custody(on: start, child: "c", device: cycle).pickup)
        let departure = try #require(timeline.custody(on: exit, child: "c", device: cycle).pickup)
        #expect(stay.start == start && stay.end == local.adding(6, to: start))
        #expect(stay.pickups == [arrival, departure])
        #expect(arrival.parentID == "A" && arrival.time == local.time(on: start, minute: 480) && arrival.location == "Front entrance")
        #expect(departure.parentID == "B" && departure.time == local.time(on: exit, minute: 540) && departure.location == "School office")
        #expect(timeline.custody(on: local.adding(1, to: start), child: "c", device: cycle).pickup == nil)
        let saved = ScheduleDraft(cycle: cycle, parentID: "A", childID: "c").cycle(parent: "A", coParent: "B")
        #expect(saved.handoffLocation == cycle.handoffLocation && saved.initialPickupLocation == cycle.initialPickupLocation)
        cycle.initialPickupLocation = nil
        #expect(cycle.custody(on: start).pickup?.location == nil)
    }

    @Test func siblingsShareOnlyMatchingStaysAndIdenticalPickups() throws {
        let children = ["Everett", "Avery", "Riley"].map { name in
            CustodySetupChild(FamilyRecord(kind: "child", payload: ["firstName": name]))
        }
        let everett = children[0].id, avery = children[1].id, riley = children[2].id
        var rotation = rule(.custom, on: "2026-11-04")
        rotation.blocks = [CustodyBlock(firstParent: false, days: 8), CustodyBlock(firstParent: true, days: 7)]
        rotation.initialPickupMinute = 480
        rotation.handoffMinute = 480
        rotation.initialPickupLocation = "Mom’s home"
        rotation.handoffLocation = "Dad’s home"
        let shared = FamilyRecord(kind: "proposal", payload: ["type": "cycle", "status": "approved", "child": everett,
            "start": rotation.anchor, "cycle": try rotation.encoded(), "baseRevision": "0"])
        let timeline = CustodyTimeline(records: [shared], zone: local.calendar.timeZone)
        var shorter = rotation
        shorter.blocks[0].days = 7
        var devices = [avery: rotation, riley: shorter]
        let night = try #require(local.date("2026-11-07"))
        let summary = try #require(timeline.familyStay(containing: night, childID: avery, children: children) { devices[$0] })
        #expect(summary.children == Array(children.prefix(2)))
        #expect(summary.stay.parentID == "B")
        #expect(summary.stay.start == local.date("2026-11-04"))
        #expect(summary.stay.end == local.date("2026-11-11"))
        #expect(summary.pickups.map(\.childIDs) == [[everett, avery], [everett, avery]])
        let departure = try #require(local.date("2026-11-12"))
        #expect(summary.pickups.map(\.pickup) == [
            CustodyPickup(time: local.time(on: summary.stay.start, minute: 480), parentID: "B", location: "Mom’s home"),
            CustodyPickup(time: local.time(on: departure, minute: 480), parentID: "A", location: "Dad’s home")
        ])
        #expect(timeline.custody(on: night, child: everett).pickup == nil)

        devices[avery]?.initialPickupLocation = "School office"
        let separate = timeline.familyStays(on: "2026-11-07", children: children) { devices[$0] }
        #expect(separate.map { $0.children.map(\.id) } == [[everett], [avery], [riley]])
        #expect(separate[0].pickups.map(\.childIDs) == [[everett], [everett]])
        #expect(separate[0].pickups.map { $0.pickup.location } == ["Mom’s home", "Dad’s home"])
        #expect(separate[1].pickups.map { $0.pickup.location } == ["School office", "Dad’s home"])
        let cards = FamilyCustodyStay.groupedByOvernight(separate, childOrder: children)
        #expect(cards.map { $0.children.map(\.id) } == [[everett, avery], [riley]])
        #expect(cards[0].stay.end == local.date("2026-11-11"))
        #expect(cards[1].stay.end == local.date("2026-11-10"))
        devices[avery]?.initialPickupMinute = nil
        let oneArrival = try #require(timeline.familyStay(containing: night, childID: avery, children: children) { devices[$0] })
        #expect(oneArrival.children.map(\.id) == [avery])
        #expect(oneArrival.pickups.map(\.childIDs) == [[avery]])
        #expect(oneArrival.pickups.first?.pickup.location == "Dad’s home")

        let december = try #require(local.date("2026-12-01"))
        let acrossMonths = try #require(timeline.familyStay(containing: december, childID: everett, children: children) { devices[$0] })
        #expect(acrossMonths.children.map(\.id) == [everett, avery])
        #expect(acrossMonths.stay.start == local.date("2026-11-27"))
        #expect(acrossMonths.stay.end == local.date("2026-12-03"))
    }

    @Test func familyStaysGroupByParentAndInclusiveCivilRangeInSetupOrder() {
        let children = ["Everett", "Julan", "Everett", "Lee", "Sam", "Riley"].map {
            CustodySetupChild(FamilyRecord(kind: "child", payload: ["firstName": $0]))
        }
        var first = rule(.custom, on: "2026-11-29")
        first.blocks = [CustodyBlock(firstParent: true, days: 3), CustodyBlock(firstParent: false, days: 3)]
        first.handoffMinute = 9 * 60
        var later = first
        later.anchor = "2026-12-01"
        var opposite = first
        opposite.blocks.reverse()
        var ongoing = later
        ongoing.blocks = [CustodyBlock(firstParent: true, days: 3)]
        let devices = [children[0].id: first, children[1].id: later, children[2].id: first,
                       children[3].id: opposite, children[4].id: ongoing]
        var resolved: [String] = []
        let timeline = CustodyTimeline(records: [], zone: local.calendar.timeZone)
        let stays = timeline.familyStays(on: "2026-12-01", children: children) { id in
            resolved.append(id)
            return devices[id]
        }
        #expect(resolved == children.map(\.id))
        #expect(stays.map(\.children) == [[children[0], children[2]], [children[1]], [children[3]], [children[4]]])
        #expect(stays.map(\.stay.parentID) == ["A", "A", "B", "A"])
        #expect(stays.map { $0.days.key($0.stay.start) } == ["2026-11-29", "2026-12-01", "2026-11-29", "2026-12-01"])
        #expect(stays.map { $0.stay.end.map($0.days.key) } == ["2026-12-01", "2026-12-03", "2026-12-01", nil])
        #expect(stays.first?.pickups.map(\.childIDs) == [[children[0].id, children[2].id]])
    }

    @Test func approvedSwapChangesOnlyBothSelectedNightsAndChildren() throws {
        let children = (1...3).map { _ in FamilyRecord(kind: "child", payload: [:]).id }
        var cycle = rule(.weekly, on: "2026-11-01")
        cycle.handoffMinute = 480
        cycle.handoffLocation = "School office"
        cycle.initialPickupMinute = 660
        cycle.initialPickupLocation = "Library"
        let base = try children.map { id in
            FamilyRecord(kind: "proposal", payload: ["type": "cycle", "status": "approved", "child": id,
                "start": cycle.anchor, "cycle": try cycle.encoded(), "baseRevision": "0"])
        }
        let childIDs = String(decoding: try JSONEncoder().encode(Array(children.prefix(2))), as: UTF8.self)
        var swap = FamilyRecord(kind: "proposal", payload: ["type": "swap", "status": "pending", "baseRevision": "3",
            "child": children[0], "childIDs": childIDs, "start": "2026-11-18", "returnNight": "2026-11-10",
            "replacement": "B", "returnReplacement": "A"])
        let first = try #require(local.date("2026-11-18"))
        let second = try #require(local.date("2026-11-10"))
        let pending = CustodyTimeline(records: base + [swap], zone: local.calendar.timeZone)
        #expect(children.allSatisfy { pending.custody(on: first, child: $0).overnightOwner == "A" })
        #expect(children.allSatisfy { pending.custody(on: second, child: $0).overnightOwner == "B" })
        swap.payload["status"] = "approved"
        let approved = CustodyTimeline(records: base + [swap], zone: local.calendar.timeZone)
        for child in children.prefix(2) {
            let pickupOnFirst = CustodyPickup(time: local.time(on: first, minute: 480), parentID: "B", location: "School office")
            let pickupOnSecond = CustodyPickup(time: local.time(on: second, minute: 480), parentID: "A", location: "School office")
            #expect(approved.custody(on: first, child: child).pickup == pickupOnFirst)
            #expect(approved.custody(on: second, child: child).pickup == pickupOnSecond)
            let stay = try #require(approved.stay(containing: second, child: child))
            #expect(stay.start == second && stay.end == second)
            let nextNight = local.adding(1, to: second)
            let returnToRotation = CustodyPickup(time: local.time(on: nextNight, minute: 480), parentID: "B", location: "School office")
            #expect(stay.pickups == [pickupOnSecond, returnToRotation])
            for offset in 1..<8 {
                let between = local.adding(offset, to: second)
                #expect(approved.custody(on: between, child: child).overnightOwner == cycle.holder(on: between))
            }
        }
        #expect(approved.custody(on: first, child: children[2]).overnightOwner == "A")
        #expect(approved.custody(on: second, child: children[2]).overnightOwner == "B")

        swap.payload["start"] = cycle.anchor
        let atStart = CustodyTimeline(records: base + [swap], zone: local.calendar.timeZone)
        let anchor = try #require(local.date(cycle.anchor))
        let firstNight = atStart.custody(on: anchor, child: children[0])
        #expect(firstNight.overnightOwner == "B" && firstNight.pickup == nil)
        #expect(atStart.custody(on: anchor, child: children[2]).pickup?.location == "Library")
    }

    private func reviewSchedule(children: [FamilyRecord], agreements: [FamilyRecord]) -> SwapSchedule {
        let parents = [CalendarMonthParent(id: "A", name: "Patrick", isSelf: true, isSage: false),
                       CalendarMonthParent(id: "B", name: "Alexis", isSelf: false, isSage: true)]
        return SwapSchedule(day: local, familyDay: local, children: children, childNames: [:], parents: parents,
                            timeline: CustodyTimeline(records: agreements, zone: local.calendar.timeZone), cycles: [:])
    }

    @Test func swapPickerUsesCivilOvernightEvenWhenMostOfTheDayBelongsToAnotherParent() throws {
        let child = FamilyRecord(kind: "child", payload: ["firstName": "Everett"])
        var rotation = rule(.weekly, on: "2026-11-20")
        rotation.startsWithA = false
        rotation.handoffMinute = 18 * 60
        let agreement = FamilyRecord(kind: "proposal", payload: [
            "type": "cycle", "status": "approved", "start": rotation.anchor,
            "child": child.id, "cycle": try rotation.encoded()
        ])
        let base = reviewSchedule(children: [child], agreements: [agreement])
        let display = FamilyDay(zone: .gmt)
        let schedule = SwapSchedule(day: display, familyDay: local, children: [child], childNames: [:],
                                    parents: base.parents, timeline: base.timeline, cycles: [:])
        let date = try #require(display.date("2026-11-27"))
        let custody = base.timeline.monthCustody(on: display.key(date), child: child.id)
        #expect(custody.holder == "B" && custody.incoming == "A")
        #expect(custody.handoff == local.time(on: try #require(local.date("2026-11-27")), minute: 18 * 60))
        let choice = schedule.choice(on: date, for: .cover)
        #expect(choice.isAvailable && choice.night.singleParent?.id == "A")
        #expect(!schedule.choice(on: date, for: .returnNights).isAvailable)
    }

    @Test func swapPickerReevaluatesFilteredSiblingsAndApprovedOvernights() throws {
        let everett = FamilyRecord(kind: "child", payload: ["firstName": "Everett"])
        let elijah = FamilyRecord(kind: "child", payload: ["firstName": "Elijah"])
        let key = "2026-11-23"
        let date = try #require(local.date(key))
        func agreed(_ child: FamilyRecord, _ parent: String) -> FamilyRecord {
            FamilyRecord(kind: "proposal", payload: ["type": "exception", "status": "approved",
                "start": key, "child": child.id, "replacement": parent])
        }
        let first = agreed(everett, "A")
        let partial = reviewSchedule(children: [everett, elijah], agreements: [first])
        let unscheduled = partial.choice(on: date, for: .cover)
        #expect(!unscheduled.isAvailable && unscheduled.night.groups.map(\.id) == ["A", "unscheduled"])
        #expect(unscheduled.reason?.contains("Elijah needs an approved overnight on Mon, Nov 23") == true)
        #expect(unscheduled.feedbackReason == "No overnight is scheduled for Elijah.")
        let split = reviewSchedule(children: [everett, elijah], agreements: [first, agreed(elijah, "B")])
        let both = split.choice(on: date, for: .cover)
        #expect(both.night.groups.map(\.children) == [["Everett"], ["Elijah"]])
        #expect(!both.isAvailable && both.reason?.contains("Elijah is with Alexis on Mon, Nov 23") == true)
        #expect(both.feedbackReason == "Elijah is with Alexis.")
        #expect(split.choice(on: date, for: .returnNights).feedbackReason == "Everett is with Patrick.")
        var oneChild = reviewSchedule(children: [everett], agreements: [first, agreed(elijah, "B")])
        #expect(oneChild.choice(on: date, for: .cover).isAvailable)
        #expect(oneChild.choice(on: date, for: .cover).feedbackReason == nil)
        oneChild.includesRemovedChild = true
        #expect(!oneChild.choice(on: date, for: .cover).isAvailable)
        #expect(oneChild.choice(on: date, for: .cover).feedbackReason == oneChild.childSelectionProblem)
        #expect(oneChild.firstConflict(in: SwapNights(taking: [], giving: [key]))?.date == date)

        let device = rule(.weekly, on: "2026-11-16")
        let saved = SwapSchedule(day: local, familyDay: local, children: [everett], childNames: [:],
                                 parents: partial.parents, timeline: partial.timeline, cycles: [everett.id: device])
        let prior = saved.choice(on: local.adding(-1, to: date), for: .cover)
        #expect(prior.night.singleParent?.id == "A" && !prior.isAvailable)
        #expect(prior.feedbackReason == "Everett needs an approved overnight on Sun, Nov 22.")
        #expect(saved.choice(on: date, for: .cover).isAvailable)
    }

    @Test(arguments: [SwapSide.cover, .returnNights])
    func unavailableNightFeedbackUsesTheSelectedChildrenAndCurrentLeg(_ side: SwapSide) throws {
        let children = ["Everett", "Elijah", "Jordon", "Julio"].map {
            FamilyRecord(kind: "child", payload: ["firstName": $0])
        }
        let key = "2026-11-29"
        let date = try #require(local.date(key))
        let owner = side == .cover ? "B" : "A"
        let name = side == .cover ? "Alexis" : "Patrick"
        func choice(owners: [String?]) -> SwapSchedule.Choice {
            let agreements = zip(children, owners).compactMap { child, owner -> FamilyRecord? in
                guard let owner else { return nil }
                return FamilyRecord(kind: "proposal", payload: ["type": "exception", "status": "approved",
                    "start": key, "child": child.id, "replacement": owner])
            }
            return reviewSchedule(children: children, agreements: agreements).choice(on: date, for: side)
        }
        let allowedOwner = side == .cover ? "A" : "B"
        #expect(choice(owners: [owner, owner, owner, owner]).feedbackReason == "All 4 children are with \(name).")
        #expect(choice(owners: [owner, allowedOwner, owner, allowedOwner]).feedbackReason == "Everett and Jordon are with \(name).")
        #expect(choice(owners: [nil, allowedOwner, allowedOwner, allowedOwner]).feedbackReason == "No overnight is scheduled for Everett.")
    }

    @Test func swapPickerReservationsFollowTheSameDatesAsDraftValidation() throws {
        let child = FamilyRecord(kind: "child", payload: ["firstName": "Everett"])
        let cycle = rule(.weekly, on: "2026-12-28")
        let record = FamilyRecord(kind: "proposal", payload: ["type": "cycle", "status": "approved",
            "child": child.id, "start": cycle.anchor, "cycle": try cycle.encoded()])
        var schedule = reviewSchedule(children: [child], agreements: [record])
        let draft = SwapNights(taking: ["2027-01-04"], giving: ["2026-12-30", "2027-01-01"])
        #expect(schedule.firstConflict(in: draft) == nil)
        // The production reservation applies to the family's exact dates, including another child's pickup.
        let held = FamilyRecord(kind: "proposal", payload: ["type": "pickup", "status": "pending",
            "child": "another-child", "start": "2027-01-01"])
        let newYear = try #require(local.date("2027-01-01"))
        let december = try #require(local.date("2026-12-30"))
        schedule.pendingRequests = [held]
        let conflicted = schedule.choice(on: newYear, for: .cover)
        #expect(conflicted.reservation?.id == held.id && !conflicted.isAvailable)
        #expect(conflicted.feedbackReason == "A pickup change is pending for this date.")
        #expect(schedule.canViewRequest(held))
        #expect(schedule.choice(on: newYear, for: .returnNights).reason == "A pickup change is pending for this date.")
        #expect(schedule.choice(on: newYear, for: .returnNights).feedbackReason == conflicted.feedbackReason)
        #expect(schedule.choice(on: december, for: .cover).isAvailable)
        #expect(schedule.firstConflict(in: draft)?.date == newYear)
        #expect(schedule.firstConflict(in: draft, side: .returnNights) == nil)
        schedule.pendingRequests.removeAll()
        #expect(schedule.firstConflict(in: draft) == nil && schedule.choice(on: newYear, for: .cover).isAvailable)
        #expect(!schedule.canViewRequest(held))
        #expect(draft.giving == ["2026-12-30", "2027-01-01"] && draft.taking == ["2027-01-04"])
    }

    @Test(arguments: [
        ("swap", "", "A swap is pending for this night."),
        ("exception", "", "An overnight change is pending for this night."),
        ("pickup", "", "A pickup change is pending for this date."),
        ("dropoff", "", "A drop-off change is pending for this date."),
        ("handoff", "pickup", "A pickup change is pending for this date."),
        ("handoff", "dropoff", "A drop-off change is pending for this date."),
        ("handoff", "", "A pickup or drop-off change is pending for this date."),
        ("other", "", "A schedule request is pending for this date.")
    ]) func swapPickerExplainsTheBlockingProposal(type: String, direction: String, expected: String) throws {
        let key = "2026-11-24"
        let child = FamilyRecord(kind: "child", payload: ["firstName": "Everett"])
        let record = FamilyRecord(kind: "proposal", payload: ["type": type, "direction": direction,
            "child": child.id, "status": "pending", "start": key, "returnNight": "2026-11-25"])
        #expect(ScheduleRequestScope.reservationExplanation(for: record) == expected)
        if ["swap", "exception", "pickup"].contains(type) {
            var schedule = reviewSchedule(children: [child], agreements: [])
            schedule.pendingRequests = [record]
            let date = try #require(local.date(key))
            for side in SwapSide.allCases {
                let choice = schedule.choice(on: date, for: side)
                #expect(choice.reservation?.id == record.id)
                #expect(choice.feedbackReason == expected)
            }
        }
    }

    @Test func swapReviewCountsNightsOnceAndGroupsTheActualTransfers() throws {
        let children = ["Everett", "Elijah", "Jordon", "Julio"].map { FamilyRecord(kind: "child", payload: ["firstName": $0]) }
        let cycle = rule(.twoTwoThree, on: "2026-11-25")
        let cycleJSON = try cycle.encoded()
        let schedule = reviewSchedule(children: children, agreements: children.map {
            FamilyRecord(kind: "proposal", payload: ["type": "cycle", "status": "approved", "child": $0.id,
                                                      "cycle": cycleJSON, "start": cycle.anchor])
        })
        let cover: Set<String> = ["2026-11-25", "2026-11-26", "2026-12-04", "2026-12-05", "2026-12-06"]
        let returns: Set<String> = ["2026-11-27", "2026-11-28", "2026-11-29", "2026-12-02", "2026-12-03"]
        var draft = SwapNights(taking: returns, giving: cover)
        let review = SwapReviewPlan(schedule: schedule, nights: draft)
        #expect(review.count(for: .cover) == 5)
        #expect(review.count(for: .returnNights) == 5)
        #expect(review.nights.map(\.id) == cover.union(returns).sorted())
        for night in review.nights {
            let covering = cover.contains(night.id)
            #expect(night.current.conflict == nil)
            #expect(night.current.singleParent?.name == (covering ? "Patrick" : "Alexis"))
            #expect(night.proposed?.name == (covering ? "Alexis" : "Patrick"))
        }
        let giving = review.ranges(for: .cover)
        let taking = review.ranges(for: .returnNights)
        #expect(giving.map { [local.key($0.start), local.key($0.end)] } == [
            ["2026-11-25", "2026-11-26"], ["2026-12-04", "2026-12-06"]])
        #expect(taking.map { [local.key($0.start), local.key($0.end)] } == [
            ["2026-11-27", "2026-11-29"], ["2026-12-02", "2026-12-03"]])
        #expect((giving + taking).allSatisfy { $0.childIDs == Set(children.map(\.id)) })

        draft.giving.remove("2026-12-05")
        let edited = SwapReviewPlan(schedule: schedule, nights: draft)
        #expect(edited.count(for: .cover) == 4)
        #expect(edited.count(for: .returnNights) == 5)
        #expect(!edited.nights.contains { $0.id == "2026-12-05" })
        #expect(edited.ranges(for: .cover).suffix(2).allSatisfy { $0.start == $0.end })
    }

    @Test func pendingSwapNightChangesExcludeSiblingsAlreadyWithTheProposedParent() throws {
        let parents = [CalendarMonthParent(id: "patrick", name: "Patrick", isSelf: true, isSage: false),
                       CalendarMonthParent(id: "alexis", name: "Alexis", isSelf: false, isSage: true, roleID: "co-parent")]
        let roster = ["Everett", "Elijah"].map(child(named:))
        let giving: Set<String> = ["2026-12-02", "2026-12-03", "2026-12-04"]
        let taking: Set<String> = ["2026-12-09", "2026-12-10", "2026-12-11"]
        var payload = try SwapNights(taking: taking, giving: giving).fields(takerID: "patrick", otherID: "alexis")
        payload.merge(["type": "swap", "status": "pending", "child": "Elijah", "childIDs": #"["Elijah","Everett"]"#,
                       "proposer": "patrick"]) { _, saved in saved }
        let request = FamilyRecord(kind: "proposal", payload: payload)
        let plan = try #require(SwapReviewPlan(submitted: request, day: local, parents: parents, childNames: [:]))
        let agreements = plan.nights.flatMap { night in
            roster.map { child in
                let currentID = giving.contains(night.id) ? "patrick" : "co-parent"
                let unchanged = child.id == "Elijah" && ["2026-12-02", "2026-12-09"].contains(night.id)
                return FamilyRecord(kind: "proposal", payload: [
                    "type": "exception", "status": "approved", "child": child.id, "start": night.id,
                    "replacement": unchanged ? (giving.contains(night.id) ? "co-parent" : "patrick") : currentID
                ])
            }
        }
        let timeline = CustodyTimeline(records: agreements + [request], zone: local.calendar.timeZone)
        let rows = plan.nightChanges(for: request, roster: roster, timeline: timeline, parents: parents)
        #expect(rows.map(\.id) == giving.union(taking).sorted())
        #expect(rows.map { local.key($0.date) } == rows.map(\.id))
        #expect(rows.allSatisfy { $0.transitions.count == 1 })
        for row in rows {
            let change = try #require(row.transitions.first)
            let onlyEverett = row.id == "2026-12-02" || row.id == "2026-12-09"
            #expect(change.isSingleChildSubset == onlyEverett)
            #expect(change.childNames == (onlyEverett ? ["Everett"] : ["Everett", "Elijah"]))
            #expect(change.currentID == (giving.contains(row.id) ? "patrick" : "alexis"))
            #expect(change.proposed.id == (giving.contains(row.id) ? "alexis" : "patrick"))
        }
    }

    @Test func pendingSwapNightChangesKeepDifferentTransfersUnderOneDateAndOmitAWholeUnchangedDate() throws {
        let parents = [CalendarMonthParent(id: "A", name: "Patrick", isSelf: false, isSage: false),
                       CalendarMonthParent(id: "B", name: "Alexis", isSelf: true, isSage: true)]
        let roster = ["Everett", "Elijah"].map(child(named:))
        let request = FamilyRecord(kind: "proposal", payload: [
            "type": "swap", "status": "pending", "child": "Everett", "childIDs": #"["Everett","Elijah"]"#,
            "proposer": "B", "start": "2026-12-31", "replacement": "B", "returnNight": "2027-01-02", "returnReplacement": "A"
        ])
        let plan = try #require(SwapReviewPlan(submitted: request, day: local, parents: parents, childNames: [:]))
        var agreements = roster.map { child in
            FamilyRecord(kind: "proposal", payload: ["type": "exception", "status": "approved", "child": child.id,
                                                      "start": "2027-01-02", "replacement": "A"])
        }
        agreements.append(FamilyRecord(kind: "proposal", payload: [
            "type": "exception", "status": "approved", "child": "Everett", "start": "2026-12-31", "replacement": "A"
        ]))
        let timeline = CustodyTimeline(records: agreements, zone: local.calendar.timeZone)
        let rows = plan.nightChanges(for: request, roster: roster, timeline: timeline, parents: parents)
        #expect(rows.map(\.id) == ["2026-12-31"])
        let changes = try #require(rows.first).transitions
        #expect(changes.map(\.currentID) == ["A", nil])
        #expect(changes.map(\.proposed.id) == ["B", "B"])
        #expect(changes.map(\.childNames) == [["Everett"], ["Elijah"]])
        #expect(changes.allSatisfy { !$0.isSingleChildSubset })
    }

    @Test func receiptKeepsTheAcceptedAssignmentAfterANewerScheduleOverridesIt() throws {
        // A one-for-one agreement stored before multi-night arrays existed.
        let agreed = FamilyRecord(kind: "proposal", payload: [
            "type": "swap", "status": "approved", "child": "Everett", "childIDs": "[\"Everett\",\"Julio\"]",
            "start": "2026-03-08", "replacement": "Alexis", "returnNight": "2026-03-09",
            "returnReplacement": "Patrick", "baseRevision": "1", "childNames": "{\"Everett\":\"Everett\",\"Julio\":\"Julio\"}"
        ])
        let later = FamilyRecord(kind: "proposal", payload: [
            "type": "exception", "status": "approved", "child": "Everett", "start": "2026-03-08",
            "replacement": "Patrick", "baseRevision": "2"
        ])
        let timeline = CustodyTimeline(records: [agreed, later], zone: local.calendar.timeZone)
        let first = try #require(local.date("2026-03-08"))
        #expect(timeline.custody(on: first, child: "Everett").overnightOwner == "Patrick")
        #expect(timeline.custody(on: first, child: "Julio").overnightOwner == "Alexis")
        let receipt = AcceptedScheduleDates(record: agreed, day: local)
        #expect(receipt.canUseStrips)
        #expect(receipt.months.map { $0.runs.map(\.count) } == [[2]])
        #expect(receipt.nights.map { $0.assignments.map(\.parentID) } == [["Alexis"], ["Patrick"]])
        #expect(receipt.nights.allSatisfy { $0.assignments.first?.childIDs == ["Everett", "Julio"] })
        var renamed = FamilyRecord(kind: "child", payload: ["firstName": "Ev"])
        renamed.id = "Everett"
        #expect(ScheduleRequestScope.childNames(for: agreed, children: [renamed]) == ["Ev", "Julio"])
    }

    @Test func acceptedRotationReceiptKeepsTheEntireRecordedCycleAfterALaterChange() throws {
        var cycle = rule(.twoTwoThree, on: "2026-11-30")
        cycle.parentA = "Patrick"
        cycle.parentB = "Alexis"
        cycle.startsAtFirstBlock = true
        cycle.handoffMinute = 540
        let agreed = FamilyRecord(kind: "proposal", payload: [
            "type": "cycle", "status": "approved", "start": cycle.anchor, "cycle": try cycle.encoded(),
            "child": "Everett", "proposer": "Patrick", "baseRevision": "0"
        ])
        let later = FamilyRecord(kind: "proposal", payload: [
            "type": "exception", "status": "approved", "start": "2026-12-04", "end": "2026-12-04",
            "child": "Everett", "replacement": "Alexis", "baseRevision": "1"
        ])
        let timeline = CustodyTimeline(records: [agreed, later], zone: local.calendar.timeZone)
        let changed = try #require(local.date("2026-12-04"))
        #expect(timeline.custody(on: changed, child: "Everett").overnightOwner == "Alexis")

        let saved = try #require(CustodyCycle.decode(agreed.payload))
        let receipt = AcceptedScheduleDates(cycle: saved, childIDs: ScheduleRequestScope.childIDs(in: agreed))
        #expect(!receipt.canUseStrips)
        #expect(receipt.months.map(\.id) == ["2026-11", "2026-12"])
        #expect(receipt.months.map { $0.nights.count } == [1, 13])
        let start = try #require(local.date("2026-11-30"))
        #expect(receipt.nights.map(\.id) == (0..<14).map { local.key(local.adding($0, to: start)) })
        #expect(receipt.nights.map { $0.assignments.first?.parentID } == [
            "Patrick", "Patrick", "Alexis", "Alexis", "Patrick", "Patrick", "Patrick",
            "Alexis", "Alexis", "Patrick", "Patrick", "Alexis", "Alexis", "Alexis"
        ])
        #expect(receipt.nights.allSatisfy { $0.assignments.first?.childIDs == ["Everett"] })
    }

    @Test(arguments: [("2026-03-07", "2026-03-10", 23.0), ("2026-10-31", "2026-11-03", 25.0)])
    func acceptedCustomRotationReceiptUsesTheSavedLocalDays(_ start: String, _ end: String, _ hours: Double) throws {
        var cycle = rule(.custom, on: start)
        cycle.zoneID = "America/Los_Angeles"
        let receipt = AcceptedScheduleDates(cycle: cycle, childIDs: ["Everett"])
        try #require(receipt.nights.count == 4)
        #expect(receipt.nights.first?.id == start && receipt.nights.last?.id == end)
        #expect(receipt.nights.map { $0.assignments.first?.parentID } == ["A", "B", "B", "B"])
        #expect(receipt.nights[2].date.timeIntervalSince(receipt.nights[1].date) == hours * 3600)
        #expect(receipt.nights.allSatisfy { cycle.days.calendar.component(.hour, from: $0.date) == 0 })
    }

    @Test func acceptedStripsBreakAtMissingNightsAndAtMonthBoundaries() throws {
        let dates = SwapNights(taking: ["2026-11-25", "2026-11-26", "2026-11-30"],
                               giving: ["2026-12-01", "2026-12-02"])
        var payload = try dates.fields(takerID: "Alexis", otherID: "Patrick")
        payload.merge(["type": "swap", "status": "approved", "child": "Everett"]) { _, new in new }
        let receipt = AcceptedScheduleDates(record: FamilyRecord(kind: "proposal", payload: payload), day: local)
        #expect(receipt.nights.count == 5)
        #expect(receipt.canUseStrips)
        #expect(receipt.months.map(\.id) == ["2026-11", "2026-12"])
        #expect(receipt.months.map { $0.runs.map { $0.map(\.id) } } ==
                [[["2026-11-25", "2026-11-26"], ["2026-11-30"]], [["2026-12-01", "2026-12-02"]]])
    }

    @Test @MainActor func swapReviewBandsKeepMonthsAndGapsAndFitAtMostTwoRows() throws {
        let keys = ["2026-11-25", "2026-11-26", "2026-11-28", "2026-12-04", "2026-12-05"]
        let dates = try keys.map { try #require(local.date($0)) }
        let returnNight = try #require(local.date("2026-11-27"))
        func layout(width: CGFloat) -> SwapReviewDateLayout {
            SwapReviewDateLayout.exchange(offered: dates, requested: [returnNight], day: local, locale: Locale(identifier: "en_US"),
                                          includesYears: false, availableWidth: width, scale: 1).offered
        }
        let roomy = layout(width: 340)
        #expect(roomy.bandRows.count == 1)
        #expect(roomy.bandRows.flatMap { $0.map(\.title) } == ["November", "December"])
        #expect(roomy.bandRows.flatMap { $0 }.flatMap { $0.runs }.map { $0.dates.map(local.key) } ==
                [Array(keys[0...1]), [keys[2]], Array(keys[3...4])])
        #expect(layout(width: 184).bandRows.count == 2)
        let crowded = layout(width: 120)
        #expect(crowded.bandRows.isEmpty)
        #expect(crowded.hiddenNightCount == 2)
    }

    @Test(arguments: [false, true]) @MainActor
    func swapReviewRangesCountOnlyUnshownNightsAndSpanCivilMonths(scatteredOffer: Bool) throws {
        let start = try #require(local.date("2026-11-25"))
        let offerOffsets = scatteredOffer ? [0, 3, 9, 10, 11] : Array(0..<12)
        let requestedOffsets = [14, 15, 16, 21, 22, 23, 27, 28, 29, 34, 35, 36]
        let offered = offerOffsets.map { local.adding($0, to: start) }
        let requested = requestedOffsets.map { local.adding($0, to: start) }
        let dates = SwapReviewDateLayout.exchange(offered: offered, requested: requested, day: local,
                                                  locale: Locale(identifier: "en_US"), includesYears: false,
                                                  availableWidth: 340, scale: 1)

        #expect(dates.offered.bandRows.isEmpty && dates.requested.bandRows.isEmpty)
        #expect(dates.offered.runs.flatMap(\.dates) == offered)
        #expect(dates.requested.runs.flatMap(\.dates) == requested)
        #expect(dates.offered.hiddenNightCount == (scatteredOffer ? 3 : 0))
        #expect(dates.requested.hiddenNightCount == 6)
        #expect(dates.requested.runs.map { $0.dates.count } == [3, 3, 3, 3])
        #expect(dates.requested.runs.prefix(2).map(dates.requested.rangeLabel) == ["Dec 9–11", "Dec 16–18"])
        if scatteredOffer {
            #expect(dates.offered.runs.map { $0.dates.count } == [1, 1, 3])
        } else {
            let continuous = try #require(dates.offered.runs.first)
            #expect(continuous.dates.count == 12)
            #expect(dates.offered.rangeLabel(continuous) == "Nov 25–Dec 6")
        }
    }

    @Test @MainActor func swapReviewAlignsSingleNightsWithTheOppositeCalendarInEitherDirection() throws {
        let friday = try #require(local.date("2026-11-27"))
        let others = [-2, -1, 2].map { local.adding($0, to: friday) }
        func exchange(_ offered: [Date], _ requested: [Date]) -> (offered: SwapReviewDateLayout,
                                                                   requested: SwapReviewDateLayout,
                                                                   columnWidth: CGFloat) {
            SwapReviewDateLayout.exchange(offered: offered, requested: requested, day: local, locale: Locale(identifier: "en_US"),
                                          includesYears: false, availableWidth: 340, scale: 1)
        }
        for count in 2...3 {
            let multiple = Array(others.prefix(count))
            let forward = exchange([friday], multiple)
            let reverse = exchange(multiple, [friday])
            #expect(forward.columnWidth == reverse.columnWidth)
            for single in [forward.offered, reverse.requested] {
                #expect(single.bandRows.first?.first?.runs.first?.dates == [friday])
            }
            let expectedRuns = count == 2 ? [multiple] : [Array(multiple.prefix(2)), [multiple[2]]]
            #expect(forward.requested.bandRows.first?.first?.runs.map(\.dates) == expectedRuns)
            #expect(reverse.offered.bandRows.first?.first?.runs.map(\.dates) == expectedRuns)
        }
    }

    @Test(arguments: [1, 2]) @MainActor
    func swapReviewShowsBothSmallSelectionsAsCalendarBands(nightCount: Int) throws {
        let wednesday = try #require(local.date("2026-11-25"))
        let offered = Array([wednesday, local.adding(1, to: wednesday)].prefix(nightCount))
        let requested = Array([local.adding(2, to: wednesday), local.adding(4, to: wednesday)].prefix(nightCount))
        let dates = SwapReviewDateLayout.exchange(offered: offered, requested: requested, day: local,
                                                  locale: Locale(identifier: "en_US"), includesYears: false,
                                                  availableWidth: 340, scale: 1)
        #expect(dates.offered.bandRows.first?.first?.runs.map(\.dates) == [offered])
        #expect(dates.requested.bandRows.first?.first?.runs.map(\.dates) == requested.map { [$0] })
        #expect(dates.offered.hiddenNightCount == 0 && dates.requested.hiddenNightCount == 0)
    }

    @Test(arguments: [false, true]) @MainActor
    func swapReviewPairsTwoNightsWithTheOppositeCalendar(reversed: Bool) throws {
        let friday = try #require(local.date("2026-11-27"))
        let pair = [friday, local.adding(1, to: friday)]
        let three = [-2, -1, 2].map { local.adding($0, to: friday) }
        let dates = SwapReviewDateLayout.exchange(offered: reversed ? three : pair, requested: reversed ? pair : three,
                                                  day: local, locale: Locale(identifier: "en_US"), includesYears: false,
                                                  availableWidth: 340, scale: 1)
        #expect((reversed ? dates.requested : dates.offered).bandRows.first?.first?.runs.map(\.dates) == [pair])
        #expect((reversed ? dates.offered : dates.requested).bandRows.first?.first?.runs.map(\.dates) ==
                [Array(three.prefix(2)), [three[2]]])
    }

    @Test(arguments: [1, 2]) @MainActor
    func swapReviewUsesRangesOnBothSidesWhenOneCalendarNeedsRanges(shortCount: Int) throws {
        let friday = try #require(local.date("2026-11-27"))
        let short = (0..<shortCount).map { local.adding(-$0, to: friday) }
        let dates = SwapReviewDateLayout.exchange(offered: short, requested: (1...3).map { local.adding($0, to: friday) },
                                                  day: local, locale: Locale(identifier: "en_US"), includesYears: true,
                                                  availableWidth: 250, scale: 3)
        #expect(dates.offered.bandRows.isEmpty && dates.requested.bandRows.isEmpty)
        #expect(dates.offered.runs.first?.dates == short.sorted())
        #expect(dates.requested.runs.first?.dates.count == 3)
        #expect(dates.offered.hiddenNightCount == 0 && dates.requested.hiddenNightCount == 0)
        #expect(dates.columnWidth <= 250)
    }

    @Test func swapReviewSeparatesChangedChildAssignmentsAcrossDaylightSaving() {
        let children = (0..<2).map { _ in FamilyRecord(kind: "child", payload: ["firstName": "Quinn"]) }
        // The effective caregiver groups have equal sizes and identical display names.
        // The siblings switch homes on March 10 while a review of March 7–10 is open.
        var agreements: [FamilyRecord] = []
        for (index, child) in children.enumerated() {
            agreements.append(FamilyRecord(kind: "proposal", payload: [
                "type": "exception", "status": "approved", "start": "2026-03-07", "end": "2026-03-09",
                "child": child.id, "replacement": index == 0 ? "A" : "B"]))
            agreements.append(FamilyRecord(kind: "proposal", payload: [
                "type": "exception", "status": "approved", "start": "2026-03-10",
                "child": child.id, "replacement": index == 0 ? "B" : "A"]))
        }
        let schedule = reviewSchedule(children: children, agreements: agreements)
        let draft = SwapNights(taking: [], giving: ["2026-03-07", "2026-03-08", "2026-03-09", "2026-03-10"])
        let review = SwapReviewPlan(schedule: schedule, nights: draft)
        #expect(review.nights.count == 4)
        #expect(review.nights.allSatisfy { $0.current.isSplit && $0.current.conflict != nil })
        let patrick = review.ranges(for: .cover).filter { $0.current?.id == "A" }
        #expect(patrick.map(\.childIDs) == [[children[0].id], [children[1].id]])
        #expect(patrick.map { [local.key($0.start), local.key($0.end)] } == [
            ["2026-03-07", "2026-03-09"], ["2026-03-10", "2026-03-10"]])
        let alexis = review.ranges(for: .cover).filter { $0.current?.id == "B" }
        #expect(alexis.map(\.childIDs) == [[children[1].id], [children[0].id]])
    }

    @Test func unequalMultiNightSwapProjectsOnlyTheApprovedDatesAndRestoresCounters() throws {
        let taking: Set<String> = ["2026-11-04", "2026-11-18", "2026-12-02"]
        let giving: Set<String> = ["2026-11-12", "2026-12-08"]
        let swap = SwapNights(taking: taking, giving: giving)
        let cycle = rule(.weekly, on: "2026-11-01")
        let family = ["Everett", "Avery", "Riley"]
        let schedules = try family.map { child in
            FamilyRecord(kind: "proposal", payload: ["type": "cycle", "status": "approved", "child": child,
                "start": cycle.anchor, "cycle": try cycle.encoded(), "baseRevision": "0"])
        }
        var proposal = FamilyRecord(kind: "proposal", payload: try swap.fields(takerID: "B", otherID: "A"))
        proposal.payload.merge(["type": "swap", "status": "pending", "baseRevision": "3",
                                "child": "Everett", "childIDs": "[\"Everett\",\"Avery\"]"]) { _, new in new }
        #expect(SwapNights(payload: proposal.payload, takingParent: "B") == swap)
        #expect(SwapNights(payload: proposal.payload, takingParent: "A") == SwapNights(taking: giving, giving: taking))
        let decNight = try #require(local.date("2026-12-02"))
        let affectedStay = CustodyStay(parentID: "A", start: decNight, end: decNight, handoffs: [])
        #expect(ScheduleRequestScope.pending(in: [proposal], for: affectedStay, children: ["Avery"], day: local).count == 1)
        #expect(ScheduleRequestScope.pending(in: [proposal], for: affectedStay, children: ["Riley"], day: local).isEmpty)

        for status in ["pending", "approved", "declined"] {
            proposal.payload["status"] = status
            let timeline = CustodyTimeline(records: schedules + [proposal], zone: local.calendar.timeZone)
            for child in family {
                for key in taking.union(giving).union(["2026-12-01", "2026-12-07"]) {
                    let date = try #require(local.date(key))
                    var expected = cycle.holder(on: date)
                    if status == "approved" && child != "Riley" {
                        if taking.contains(key) { expected = "B" }
                        if giving.contains(key) { expected = "A" }
                    }
                    #expect(timeline.custody(on: date, child: child).overnightOwner == expected)
                }
            }
        }
        proposal.payload["firstNights"] = "[\"2026-11-04\",\"2026-11-04\"]"
        #expect(SwapNights(payload: proposal.payload) == nil)
    }

    @Test func openEndedStayIncludesEffectiveMidstayPickupsAndRespectsDistantChanges() throws {
        var permanent = rule(.custom, on: "2020-11-01")
        permanent.blocks = [CustodyBlock(firstParent: true, days: 4)]
        let base = FamilyRecord(kind: "proposal", payload: ["type": "cycle", "status": "approved", "child": "c",
            "start": permanent.anchor, "cycle": try permanent.encoded(), "baseRevision": "0"])
        permanent.anchor = "2026-11-25"
        permanent.initialPickupMinute = 9 * 60
        let amendment = FamilyRecord(kind: "proposal", payload: ["type": "cycle", "status": "approved", "child": "c",
            "start": permanent.anchor, "cycle": try permanent.encoded(), "baseRevision": "1"])
        let date = try #require(local.date("2021-11-04"))
        let timeline = CustodyTimeline(records: [amendment, base], zone: local.calendar.timeZone)
        let ongoing = try #require(timeline.stay(containing: date, child: "c"))
        #expect(ongoing.start == local.date("2020-11-01") && ongoing.end == nil)
        let summary = try #require(timeline.familyStay(containing: date, childID: "c", children: [child(named: "c")]) { _ in nil })
        let strip = CalendarMonth(stay: summary, viewedOn: date)
        #expect(strip.weeks.count == 1)
        let nights = try #require(strip.weeks.first).days.compactMap { $0 }
        #expect(nights.first?.key == "2021-10-31" && nights.last?.key == "2021-11-06")
        #expect(nights.allSatisfy { $0.overnightOwner == ongoing.parentID })
        let pickup = try #require(timeline.custody(on: local.date(permanent.anchor)!, child: "c").pickup)
        #expect(ongoing.pickups == [pickup])
        let exception = FamilyRecord(kind: "proposal", payload: ["type": "exception", "status": "approved", "child": "c",
            "start": "2040-01-01", "end": "2045-12-31", "replacement": "B", "baseRevision": "2"])
        let adjusted = CustodyTimeline(records: [exception, amendment, base], zone: local.calendar.timeZone)
        let before = try #require(adjusted.stay(containing: date, child: "c"))
        let during = try #require(adjusted.stay(containing: local.date("2043-07-20")!, child: "c"))
        let after = try #require(adjusted.stay(containing: local.date("2046-02-12")!, child: "c"))
        #expect(before.end == local.date("2039-12-31") && before.pickups == [pickup])
        #expect(during.parentID == "B" && during.start == local.date("2040-01-01") && during.end == local.date("2045-12-31"))
        #expect(after.start == local.date("2046-01-01") && after.end == nil && after.pickups.isEmpty)
    }
    @Test func pendingNeverChangesApprovedCalendar() throws {
        var cycle = rule(.twoTwoThree)
        cycle.handoffMinute = 17 * 60
        let base = FamilyRecord(kind:"proposal", payload:["status":"approved","child":"c","type":"cycle","start":cycle.anchor,"cycle":try cycle.encoded(),"baseRevision":"0"])
        var override = FamilyRecord(kind:"proposal",payload:["status":"pending","child":"c","type":"exception","start":"2026-03-04","end":"2026-03-04","replacement":"A","baseRevision":"1"])
        let target = local.date("2026-03-04")!
        let pending = FamilyCalendarData.custody(on: target, child:"c", records:[base,override], zone:local.calendar.timeZone)
        #expect(pending.holder == "A")
        #expect(pending.incoming == "B")
        #expect(pending.handoff == local.time(on:target, minute:1020))
        override.payload["status"] = "approved"
        let agreed = FamilyCalendarData.custody(on: target, child:"c",records:[base,override],zone:local.calendar.timeZone)
        #expect(agreed.holder == "A")
        #expect(agreed.incoming == nil)
        #expect(FamilyCalendarData.custody(on:target, child:"other",records:[base,override],zone:local.calendar.timeZone).holder == nil)
    }
    @Test func weeklyEventSingleMoveAndFutureRemoval() throws {
        var value = CalendarEventValue(date:"2026-03-02")
        value.weekly = true
        value.title = "School conference"
        let record = FamilyRecord(kind:"event",payload:value.payload)
        let nextMonday = local.date("2026-03-09")!
        let occurrence = try #require(EventSchedule.occurrences(on:nextMonday,in:record,day:local).first)
        var edited = occurrence.value
        edited.date = "2026-03-10"
        let adjusted = try EventSchedule.changing(occurrence,to:edited,scope:.one)
        #expect(EventSchedule.occurrences(on:nextMonday,in:adjusted,day:local).isEmpty)
        #expect(EventSchedule.occurrences(on:local.date(edited.date)!,in:adjusted,day:local).first?.originalDate == "2026-03-09")
        let third = try #require(EventSchedule.occurrences(on:local.date("2026-03-16")!,in:adjusted,day:local).first)
        let shortened = try EventSchedule.changing(third,to:nil,scope:.future)
        #expect(EventSchedule.occurrences(on:local.date("2026-03-23")!,in:shortened,day:local).isEmpty)
        #expect(EventSchedule.occurrences(on:local.date("2026-03-10")!,in:shortened,day:local).count == 1)
    }
    @Test func movedEventKeepsIdentityAcrossTheExportWindow() throws {
        let origin = "2026-03-09"
        let event = FamilyRecord(kind: "event", payload: CalendarEventValue(date: origin).payload)
        let original = try #require(EventSchedule.occurrences(on: local.date(origin)!, in: event, day: local).first)
        var changed = original.value
        changed.date = "2028-01-04"
        let saved = try EventSchedule.changing(original, to: changed, scope: .one)
        let moved = try #require(EventSchedule.occurrences(on: local.date(changed.date)!, in: saved, day: local).first)
        #expect(moved.id == original.id)
        #expect(EventSchedule.value(forOriginalDate: origin, in: saved, day: local)?.date == changed.date)
    }

    @Test func monthKeepsSchoolBreaksSeparateFromCustodyAndOrdinaryEvents() throws {
        func event(_ title: String, date: String, category: String = "other", child: String = "Everett", end: String? = nil) -> FamilyRecord {
            var value = CalendarEventValue(date: date)
            value.title = title
            value.category = category
            value.endDate = end
            var record = FamilyRecord(kind: "event", payload: value.payload)
            record.payload["child"] = child
            return record
        }
        let data = [
            event("Conferences", date: "2026-11-10", category: "school"),
            event("Dentist", date: "2026-11-19"),
            event("School assembly", date: "2026-11-24", category: "school"),
            event("Thanksgiving recess", date: "2026-11-25", category: "closure", end: "2026-11-27"),
            event("Avery's lesson", date: "2026-11-26", child: "Avery"),
            event("Family outing", date: "2026-11-19", child: ""),
        ]
        let start = try #require(local.date("2026-11-01"))
        let custodyCycle = rule(.twoTwoThree, on: "2026-10-19")
        func month(_ child: String, _ filter: String) -> CalendarMonth {
            CalendarMonth(containing: start, day: local, children: [self.child(named: child)], records: data, filter: filter) { _, night in
                child == "Everett" ? custodyCycle.custody(on: night) : DayCustody()
            }
        }
        let everett = month("Everett", "All")
        #expect(everett.weeks.count == 5)
        #expect(everett.weeks.first?.days[0]?.number == 1)
        let dates = everett.weeks.flatMap { $0.days.compactMap { $0 } }
        #expect(dates.filter(\.hasEventDot).map(\.number) == [10, 19, 24])
        #expect(everett.weeks.map { $0.closureLanes.flatMap { $0.map(\.columns) } } == [[], [], [], [3...5], []])
        #expect(dates.filter { !$0.closureAnnouncements.isEmpty }.map(\.number) == [25, 26, 27])
        #expect(dates.first(where: { $0.number == 19 })?.eventTitles == ["Dentist", "Family outing"])
        #expect(dates.first(where: { $0.number == 26 })?.events.first?.value.date == "2026-11-25")
        #expect(month("Everett", "Other").weeks.allSatisfy { $0.closureLanes.isEmpty })
        let school = month("Everett", "School").weeks.flatMap { $0.days.compactMap { $0 } }
        #expect(school.filter(\.hasEventDot).map(\.number) == [10, 24])
        #expect(school.allSatisfy { $0.overnightOwner != nil })
        let avery = month("Avery", "All").weeks.flatMap { $0.days.compactMap { $0 } }
        #expect(avery.filter(\.hasEventDot).map(\.number) == [19, 26])
        #expect(avery.allSatisfy { $0.overnightOwner == nil && $0.closureAnnouncements.isEmpty })
    }

    @Test func sixRowMonthClipsSchoolBreaksAtWeekAndMonthEdges() throws {
        var value = CalendarEventValue(date: "2026-10-30")
        value.endDate = "2026-11-03"
        value.category = "closure"
        value.title = "Autumn recess"
        let data = [FamilyRecord(kind: "event", payload: value.payload)]
        func month(_ date: Date) -> CalendarMonth {
            CalendarMonth(containing: date, day: local, children: [], records: data, filter: "All") { _, _ in DayCustody() }
        }
        let october = month(try #require(local.date("2026-10-31")))
        #expect(october.weeks.last?.closureLanes.first?.map(\.columns) == [5...6])
        let november = month(try #require(local.date("2026-11-04")))
        #expect(november.weeks[0].closureLanes.first?.map(\.columns) == [0...2])
        let august = month(try #require(local.date("2026-08-31")))
        #expect(august.weeks.count == 6)
        #expect(august.weeks.allSatisfy { $0.days.count == 7 })
        #expect(august.weeks[0].days.compactMap { $0?.number } == [1])
        #expect(august.weeks[5].days.compactMap { $0?.number } == [30, 31])
    }

    @Test func decemberClosureKeepsItsTitleAndAudienceAcrossCalendarsAndEdits() throws {
        let family = ["Everett", "Julan", "Riley"].map(child(named:))
        var closure = CalendarEventValue(date: "2026-12-02")
        closure.title = "Pine Hill Winter Break"
        closure.category = "closure"
        closure.endDate = "2026-12-05"
        closure.childIDs = ["Everett", "Julan"]
        var appointment = CalendarEventValue(date: "2026-12-03")
        appointment.title = "Family appointment"
        appointment.allDay = false
        appointment.minute = 15 * 60
        appointment.endMinute = 16 * 60
        appointment.childIDs = family.map(\.id)
        let records = [closure, appointment].map { FamilyRecord(kind: "event", payload: $0.payload) }
        let december = try #require(local.date(closure.date))
        func month(for children: [CustodySetupChild], all: Bool = false) -> CalendarMonth {
            CalendarMonth(containing: december, day: local, children: children, familyChildren: family,
                          allChildren: all, records: records, filter: "All") { _, _ in DayCustody() }
        }
        let all = month(for: family, all: true)
        let band = try #require(all.weeks[0].closureLanes.first?.first)
        #expect(band.columns == 3...6 && band.title == closure.title)
        #expect(band.showsSubset && band.familyChildCount == 3)
        #expect(band.affectedNames == ["Everett", "Julan"])
        #expect(all.weeks.dropFirst().allSatisfy { $0.closureLanes.isEmpty })
        for child in family {
            let filtered = month(for: [child])
            let third = try #require(filtered.weeks[0].days[4])
            #expect(third.hasEventDot && third.eventTitles == ["Family appointment"])
            let bands = filtered.weeks[0].closureLanes.flatMap { $0 }
            if child.id == "Riley" {
                #expect(bands.isEmpty && third.events.count == 1)
            } else {
                #expect(bands.count == 1 && bands.first?.id == band.id)
                #expect(bands.first?.showsSubset == false && bands.first?.affectedNames == band.affectedNames)
                #expect(third.events.count == 2 && third.closureAnnouncements.count == 1)
                #expect(third.closureAnnouncements.first?.contains("Julan") == true)
            }
        }
        let third = try #require(all.weeks[0].days[4])
        let occurrence = try #require(third.events.first { $0.id == band.id })
        #expect(occurrence.value == closure)
        var edited = occurrence.value
        edited.location = "Pine Hill"
        let saved = try EventSchedule.changing(occurrence, to: edited, scope: .one)
        #expect(saved.id == records[0].id && saved.payload["title"] == closure.title)
        #expect(EventSchedule.value(forOriginalDate: closure.date, in: saved, day: local) == edited)
    }

    @Test func overlappingClosuresWithMatchingTitlesKeepIndependentLanesAndLegacyTitleIsDisplayOnly() throws {
        let family = ["Everett", "Julan", "Riley"].map(child(named:))
        var school = CalendarEventValue(date: "2026-12-02")
        school.title = "PD Day"
        school.category = "closure"
        school.endDate = "2026-12-05"
        school.childIDs = ["Everett"]
        var district = school
        district.date = "2026-12-05"
        district.endDate = "2026-12-07"
        district.childIDs = ["Julan"]
        let legacy = FamilyRecord(kind: "event", payload: ["date": "2026-12-01", "category": "closure"])
        let records = [legacy] + [school, district].map { FamilyRecord(kind: "event", payload: $0.payload) }
        let december = try #require(local.date(school.date))
        let month = CalendarMonth(containing: december, day: local, children: family, records: records,
                                  filter: "School") { _, _ in DayCustody() }
        let lanes = month.weeks[0].closureLanes
        #expect(lanes.count == 2)
        #expect(lanes[0].map(\.columns) == [2...2, 3...6] && lanes[1].map(\.columns) == [6...6])
        let older = try #require(lanes[0].first)
        #expect(older.title == "School break" && !older.showsSubset && older.affectedNames == family.map(\.firstName))
        let legacyOccurrence = try #require(month.weeks[0].days[2]?.events.first)
        #expect(legacyOccurrence.value.title.isEmpty)
        #expect(legacyOccurrence.value.payload["title"] == "")
        let sameTitle = lanes.flatMap { $0 }.filter { $0.title == "PD Day" }
        #expect(sameTitle.count == 2 && sameTitle[0].id != sameTitle[1].id)
        #expect(sameTitle.map(\.affectedNames) == [["Everett"], ["Julan"]])
        let nextWeek = try #require(month.weeks[1].closureLanes.first?.first)
        #expect(nextWeek.id == sameTitle[1].id && nextWeek.columns == 0...1)
    }

    @Test func familyMonthDistinguishesSplitNightsFromHandoffsAndSharedEvents() throws {
        let children = ["Everett", "Elijah", "Jordon", "Julio"].map {
            CustodySetupChild(FamilyRecord(kind: "child", payload: ["firstName": $0]))
        }
        let julio = try #require(children.last)
        var shared = ScheduleDraft(dateKey: "2026-11-25", zoneID: local.calendar.timeZone.identifier)
            .cycle(parent: "you", coParent: "alexis")
        shared.handoffMinute = 540
        var separate = shared
        separate.pattern = .custom
        separate.blocks = [CustodyBlock(firstParent: true, days: 1), CustodyBlock(firstParent: false, days: 3)]
        var thanksgiving = CalendarEventValue(date: "2026-11-26")
        thanksgiving.title = "Thanksgiving"
        thanksgiving.childIDs = children.map(\.id)
        var closure = CalendarEventValue(date: "2026-11-23")
        closure.title = "Thanksgiving recess"
        closure.category = "closure"
        closure.endDate = "2026-11-27"
        closure.childIDs = children.map(\.id)
        let records = [thanksgiving, closure].map { FamilyRecord(kind: "event", payload: $0.payload) }
        let selectedDate = try #require(local.date("2026-11-26"))
        func month(_ scope: [CustodySetupChild]) -> CalendarMonth {
            CalendarMonth(containing: selectedDate, day: local, children: scope, records: records, filter: "All") { id, night in
                (id == julio.id ? separate : shared).custody(on: night)
            }
        }

        let family = month(children)
        let dates = family.weeks.flatMap(\.days).compactMap { $0 }
        let first = try #require(dates.first { $0.number == 25 })
        let split = try #require(dates.first { $0.number == 26 })
        let reunited = try #require(dates.first { $0.number == 27 })
        #expect(first.overnightOwner == "you" && !first.isSplitNight)
        #expect(split.isMixedDay && split.overnightOwner == nil && split.sharedBand == nil)
        #expect(split.nights.filter { $0.custody.overnightOwner == "you" }.map(\.name) == ["Everett", "Elijah", "Jordon"])
        #expect(split.nights.filter { $0.custody.overnightOwner == "alexis" }.map(\.name) == ["Julio"])
        #expect(split.eventTitles == ["Thanksgiving"] && split.hasEventDot)
        #expect(dates.filter { !$0.closureAnnouncements.isEmpty }.map(\.number) == [23, 24, 25, 26, 27])
        #expect(family.weeks[3].closureLanes.first?.map(\.columns) == [1...5])
        #expect(reunited.sharedBand == solidBand("alexis") && !reunited.isMixedDay)

        let filtered = try #require(month([julio]).weeks.flatMap(\.days).compactMap { $0 }.first { $0.number == 26 })
        #expect(filtered.sharedBand == solidBand("alexis") && !filtered.isMixedDay)
        #expect(filtered.events.map(\.id) == split.events.map(\.id))
    }

    @Test func familyMonthHandlesUnscheduledChildrenAndLegacyFamilyWideRecords() throws {
        let date = try #require(local.date("2026-11-26"))
        let scheduled = CustodySetupChild(FamilyRecord(kind: "child", payload: ["firstName": "Everett"]))
        let unscheduled = CustodySetupChild(FamilyRecord(kind: "child", payload: ["firstName": "Julio"]))
        var familyEvent = CalendarEventValue(date: "2026-11-26")
        familyEvent.title = "Family outing"
        var assignedEvent = familyEvent
        assignedEvent.title = "School meeting"
        assignedEvent.childIDs = [unscheduled.id]
        let records = [familyEvent, assignedEvent].map { FamilyRecord(kind: "event", payload: $0.payload) }
        func day(_ scope: [CustodySetupChild]) throws -> CalendarMonth.Day {
            let month = CalendarMonth(containing: date, day: local, children: scope, records: records, filter: "All") { id, _ in
                DayCustody(holder: id == unscheduled.id ? nil : "you")
            }
            return try #require(month.weeks.flatMap(\.days).compactMap { $0 }.first { $0.number == 26 })
        }
        let partial = try day([scheduled, unscheduled])
        #expect(partial.overnightOwner == nil && partial.sharedBand == nil && !partial.isMixedDay)
        #expect(partial.eventTitles == ["Family outing", "School meeting"])
        let empty = try day([])
        #expect(empty.sharedBand == solidBand("you") && !empty.isMixedDay)
        #expect(empty.eventTitles == ["Family outing"])
    }

    @Test func decemberSplitRunsFollowEachChildAcrossTransfersAndWeekEdges() throws {
        // A repeated display name also makes this a check that the grouping uses child identity.
        let first = CustodySetupChild(FamilyRecord(kind: "child", payload: ["firstName": "Riley"]))
        let second = CustodySetupChild(FamilyRecord(kind: "child", payload: ["firstName": "Riley"]))
        let date = try #require(local.date("2026-12-02"))
        func month(_ children: [CustodySetupChild]) -> CalendarMonth {
            CalendarMonth(containing: date, day: local, children: children, records: [], filter: "All") { id, date in
                let owner = id == first.id ? "you" : "alexis"
                let swapped = id == first.id ? "alexis" : "you"
                switch local.calendar.component(.day, from: date) {
                case 2...7, 9: return DayCustody(holder: owner)
                case 8: return DayCustody(holder: "alexis")
                case 10: return DayCustody(holder: owner, incoming: swapped, handoff: local.time(on: date, minute: 540))
                case 12...13: return DayCustody(holder: swapped)
                default: return DayCustody()
                }
            }
        }
        typealias Run = CalendarMonth.SplitRun
        let expected: [[Run]] = [
            [Run(columns: 3...6, isIsolated: false)], // Dec 2–5
            [Run(columns: 0...1, isIsolated: false),  // Dec 6–7
             Run(columns: 3...3, isIsolated: true),   // Dec 9 and 10 have equal counts with opposite assignments.
             Run(columns: 4...4, isIsolated: true),
             Run(columns: 6...6, isIsolated: false)], // Dec 12 continues into Sunday.
            [Run(columns: 0...0, isIsolated: false)], [], []
        ]
        #expect(month([first, second]).weeks.map(\.splitRuns) == expected)
        #expect(month([second, first]).weeks.map(\.splitRuns) == expected)
        #expect(month([first]).weeks.allSatisfy { $0.splitRuns.isEmpty })
    }

    @Test func pickupClocksUseTheirScheduleZoneInTheCombinedCalendar() throws {
        let berlin = FamilyDay(zone: try #require(TimeZone(identifier: "Europe/Berlin")))
        var schedule = ScheduleDraft(dateKey: "2026-11-25", zoneID: berlin.calendar.timeZone.identifier)
            .cycle(parent: "you", coParent: "alexis")
        schedule.initialPickupMinute = 120
        schedule.handoffMinute = 120
        for night in ["2026-11-25", "2026-11-27"] {
            let custody = schedule.custody(on: try #require(berlin.date(night)))
            let pickup = try #require(custody.pickup)
            #expect(custody.timeZone == berlin.calendar.timeZone)
            #expect(berlin.key(pickup.time) == night && local.key(pickup.time) != night)
            let label = berlin.format(pickup.time, style: .dateTime.hour().minute().timeZone(.specificName(.short)))
            #expect(local.clock(pickup.time, in: custody.timeZone) == label)
            #expect(berlin.clock(pickup.time, in: custody.timeZone) == berlin.clock(pickup.time))
        }
    }

    @Test func approvedPickupKeepsItsRecordedCivilDateAndClockInDayAndStay() throws {
        let berlin = FamilyDay(zone: try #require(TimeZone(identifier: "Europe/Berlin")))
        let child = child(named: "Everett")
        let key = "2026-11-25"
        let request = FamilyRecord(kind: "proposal", payload: [
            "type": "pickup", "status": "approved", "child": child.id, "start": key,
            "pickupMinute": "1410", "replacement": "alexis", "location": "Library"
        ])
        let timeline = CustodyTimeline(records: [request], zone: local.calendar.timeZone)
        var plan = ScheduleDraft(dateKey: key, zoneID: berlin.calendar.timeZone.identifier)
            .cycle(parent: "patrick", coParent: "alexis")
        plan.handoffMinute = 120
        let selected = try #require(berlin.date(key))
        let assignment = timeline.custody(on: selected, child: child.id, device: plan)
        let dayRow = CalendarDayAssignment(child: child, custody: assignment, days: berlin)
        let appointment = try #require(assignment.pickup)
        #expect(assignment.pickupAgreement?.id == request.id)
        #expect(assignment.overnightOwner == "patrick" && appointment.parentID == "alexis")
        #expect(appointment.time == local.time(on: try #require(local.date(key)), minute: 1410))
        #expect(local.key(appointment.time) == key && berlin.key(appointment.time) == "2026-11-26")
        #expect(dayRow.pickupZone == local.calendar.timeZone)
        #expect(timeline.custody(on: berlin.adding(1, to: selected), child: child.id, device: plan).pickup == nil)

        let stay = try #require(timeline.familyStay(containing: selected, childID: child.id, children: [child]) { _ in plan })
        #expect(stay.pickups.count == 2)
        let first = try #require(stay.pickups.first)
        #expect(first.agreement?.id == request.id && stay.stay.agreement == nil)
        #expect(first.pickup == appointment && first.sourceZone == dayRow.pickupZone)
        #expect(berlin.clock(first.pickup.time, in: first.sourceZone) == berlin.clock(appointment.time, in: dayRow.pickupZone))
        #expect(FamilyDay(zone: first.sourceZone).key(first.pickup.time) == key)
        let departure = try #require(stay.pickups.last)
        #expect(departure.sourceZone == berlin.calendar.timeZone && berlin.key(departure.pickup.time) == "2026-11-27")

        let standalone = timeline.custody(on: try #require(local.date(key)), child: child.id)
        #expect(standalone.overnightOwner == nil && standalone.pickup == appointment && standalone.timeZone == dayRow.pickupZone)
    }

    @Test func siblingsWithDifferentDepartureInstantsHaveSeparateStayCards() throws {
        let berlin = FamilyDay(zone: try #require(TimeZone(identifier: "Europe/Berlin")))
        let children = ["Everett", "Julio"].map {
            CustodySetupChild(FamilyRecord(kind: "child", payload: ["firstName": $0]))
        }
        let everett = children[0].id, julio = children[1].id
        var chicagoSchedule = ScheduleDraft(dateKey: "2026-11-25", zoneID: local.calendar.timeZone.identifier)
            .cycle(parent: "you", coParent: "alexis")
        chicagoSchedule.initialPickupMinute = 9 * 60
        chicagoSchedule.handoffMinute = 2 * 60
        var berlinSchedule = chicagoSchedule
        berlinSchedule.zoneID = berlin.calendar.timeZone.identifier
        berlinSchedule.initialPickupMinute = 16 * 60
        let devices = [everett: chicagoSchedule, julio: berlinSchedule]
        let timeline = CustodyTimeline(records: [], zone: local.calendar.timeZone)
        let arrival = local.time(on: try #require(local.date("2026-11-25")), minute: 9 * 60)
        for (childID, civil) in [(everett, local), (julio, berlin)] {
            let night = try #require(civil.date("2026-11-26"))
            let summary = try #require(timeline.familyStay(containing: night, childID: childID, children: children) { devices[$0] })
            #expect(summary.children.map(\.id) == [childID])
            #expect(summary.pickups.map(\.childIDs) == [[childID], [childID]])
            #expect(summary.pickups.allSatisfy { $0.sourceZone == civil.calendar.timeZone })
            #expect(summary.pickups.first?.pickup.time == arrival)
            let departure = try #require(summary.pickups.last?.pickup.time)
            #expect(departure == civil.time(on: try #require(civil.date("2026-11-27")), minute: 120))
            #expect(local.key(departure) == (childID == julio ? "2026-11-26" : "2026-11-27"))
        }
        let berlinNight = try #require(berlin.date("2026-11-26"))
        let legacy = try #require(timeline.familyStay(containing: berlinNight, childID: "", children: []) { _ in berlinSchedule })
        #expect(legacy.pickups.allSatisfy { $0.sourceZone == berlin.calendar.timeZone })
    }

    @Test func recurringSchoolBreakUsesCivilDatesAndKeepsOneIdentityWhenMoved() throws {
        var value = CalendarEventValue(date: "2026-10-24")
        value.category = "closure"
        value.title = "School break"
        value.endDate = "2026-10-26"
        value.weekly = true
        let record = FamilyRecord(kind: "event", payload: value.payload)
        let middle = try #require(local.date("2026-11-01"))
        let occurrence = try #require(EventSchedule.occurrences(on: middle, in: record, day: local).first)
        #expect(occurrence.originalDate == "2026-10-31")
        #expect(occurrence.value.date == "2026-10-31" && occurrence.value.endDate == "2026-11-02")
        let start = try #require(local.date(occurrence.value.date))
        #expect(local.key(occurrence.value.endingInstant(starting: start, day: local)) == "2026-11-03")
        #expect(occurrence.value.endingInstant(starting: start, day: local).timeIntervalSince(start) == 73 * 3600)
        let newStart = try #require(local.date("2026-11-04"))
        let moved = try EventSchedule.changing(occurrence, to: occurrence.value.moved(to: newStart, day: local), scope: .one)
        #expect(EventSchedule.occurrences(on: middle, in: moved, day: local).isEmpty)
        let last = try #require(local.date("2026-11-06"))
        #expect(EventSchedule.occurrences(on: last, in: moved, day: local).map(\.id) == [occurrence.id])
        #expect(EventSchedule.value(forOriginalDate: "2026-11-07", in: moved, day: local)?.endDate == "2026-11-09")
    }

    @Test func updatingResponsibleAdultsKeepsOneRecordAndClearsOldAssignmentFields() throws {
        var event = FamilyRecord(kind: "event", payload: [
            "title": "Concert", "date": "2026-12-01", "category": "closure",
            "responsibleAdultID": "patrick", "responsibleAdultName": "Patrick"
        ])
        let recordID = event.id
        let date = try #require(local.date("2026-12-01"))
        let initial = try #require(EventSchedule.occurrences(on: date, in: event, day: local).first)
        #expect(initial.value.assignedAdultIDs == ["patrick"])
        for ids in [["patrick", "alexis"], ["alexis"], []] {
            let occurrences = EventSchedule.occurrences(on: date, in: event, day: local)
            #expect(occurrences.count == 1)
            let current = try #require(occurrences.first)
            var draft = current.value
            draft.setResponsibleAdults(ids, singleName: "Alexis")
            event = try EventSchedule.changing(current, to: draft, scope: .one)
            let reopened = CalendarEventValue(payload: event.payload)
            #expect(reopened.assignedAdultIDs == ids && reopened.category == "closure" && event.id == recordID)
            #expect((event.payload["responsibleAdultIDs"] != nil) == (ids.count > 1))
            #expect((event.payload["responsibleAdultName"] != nil) == (ids.count == 1))
            #expect(reopened.responsibleAdultID == (ids.count == 1 ? ids.first : nil))
        }
    }

    @Test func responsibleAdultsRoundTripForOneAndFutureOccurrences() throws {
        var event = FamilyRecord(kind: "event", payload: [
            "title": "Practice", "date": "2026-11-24", "repeat": "weekly", "category": "other",
            "responsibleAdultID": "patrick"
        ])
        func assignments(_ date: String) -> [String]? {
            EventSchedule.value(forOriginalDate: date, in: event, day: local)?.assignedAdultIDs
        }
        let tuesday = try #require(local.date("2026-12-01"))
        let current = try #require(EventSchedule.occurrences(on: tuesday, in: event, day: local).first)
        var two = current.value
        two.setResponsibleAdults(["patrick", "alexis", "PATRICK"])
        event = try EventSchedule.changing(current, to: two, scope: .future)
        #expect(assignments("2026-11-24") == ["patrick"])
        #expect(assignments("2026-12-01") == ["patrick", "alexis"])
        let next = try #require(EventSchedule.occurrences(on: local.adding(7, to: tuesday), in: event, day: local).first)
        var exception = next.value
        exception.setResponsibleAdults([])
        event = try EventSchedule.changing(next, to: exception, scope: .one)
        #expect(assignments("2026-12-08") == [])
        #expect(assignments("2026-12-15") == ["patrick", "alexis"])
    }

    @Test func oneEventKeepsItsIdentityWhenSiblingAssignmentsOrDetailsChange() throws {
        var value = CalendarEventValue(date: "2026-11-04")
        value.title = "Library workshop"
        value.allDay = false
        value.minute = 15 * 60
        value.endMinute = 16 * 60
        value.childIDs = ["everett", "avery"]
        value.location = "North branch"
        value.responsibleAdultID = "alexis"
        value.responsibleAdultName = "Alexis"
        let event = FamilyRecord(kind: "event", payload: value.payload)
        let date = try #require(local.date(value.date))
        func entries(_ event: FamilyRecord, _ child: String) -> [CalendarOccurrence] {
            CalendarMonth(containing: date, day: local, children: [self.child(named: child)], records: [event], filter: "All") { _, _ in DayCustody() }
                .weeks.flatMap(\.days).compactMap { $0 }.filter { $0.key == value.date }.flatMap(\.events)
        }
        let everett = try #require(entries(event, "everett").first)
        #expect(everett.value == value)
        #expect(entries(event, "avery").map(\.id) == [everett.id])
        #expect(entries(event, "riley").isEmpty)
        var edit = everett.value
        edit.childIDs = ["avery", "riley"]
        edit.location = nil
        edit.responsibleAdultID = nil
        edit.responsibleAdultName = nil
        let saved = try EventSchedule.changing(everett, to: edit, scope: .one)
        #expect(saved.id == event.id && saved.payload["child"] == "avery")
        #expect(entries(saved, "everett").isEmpty)
        #expect(entries(saved, "avery").map(\.id) == [everett.id])
        #expect(entries(saved, "riley").map(\.value) == [edit])
    }

    @Test func recurrenceEditPreservesLegacyAdultNameWithoutAssigningAnAccount() throws {
        var record = FamilyRecord(kind: "event", payload: [
            "date": "2026-11-04", "title": "Library", "repeat": "weekly", "responsibleAdultName": "Taylor"
        ])
        let date = try #require(local.date("2026-11-11"))
        let occurrence = try #require(EventSchedule.occurrences(on: date, in: record, day: local).first)
        var changed = occurrence.value
        changed.location = "Main branch"
        record = try EventSchedule.changing(occurrence, to: changed, scope: .one)
        let revised = try #require(EventSchedule.value(forOriginalDate: "2026-11-11", in: record, day: local))
        #expect(revised.responsibleAdultName == "Taylor" && revised.responsibleAdultID == nil)
        let following = try #require(EventSchedule.value(forOriginalDate: "2026-11-18", in: record, day: local))
        #expect(following.responsibleAdultName == "Taylor" && following.location == nil)
    }

    @Test func legacyAndRecurringEventsResolveChildrenPerOccurrence() throws {
        var value = CalendarEventValue(date: "2026-11-04")
        value.weekly = true
        let familyWide = FamilyRecord(kind: "event", payload: value.payload)
        let start = try #require(local.date(value.date))
        let familyOccurrence = try #require(EventSchedule.occurrences(on: start, in: familyWide, day: local).first)
        #expect(familyOccurrence.value.includes(childID: "avery"))
        var record = familyWide
        record.payload["child"] = "everett"
        let next = try #require(local.date("2026-11-11"))
        let legacy = try #require(EventSchedule.occurrences(on: next, in: record, day: local).first)
        #expect(legacy.value.childIDs == ["everett"])
        var adjusted = legacy.value
        adjusted.childIDs = ["avery", "riley"]
        record = try EventSchedule.changing(legacy, to: adjusted, scope: .future)
        let following = try #require(local.date("2026-11-18"))
        var oldOverride = value
        oldOverride.date = local.key(following)
        oldOverride.title = "Time changed"
        record.payload["one.2026-11-18"] = String(decoding: try JSONEncoder().encode(oldOverride), as: UTF8.self)
        let inherited = try #require(EventSchedule.occurrences(on: following, in: record, day: local).first)
        #expect(inherited.value.childIDs == adjusted.childIDs)
        #expect(EventSchedule.value(forOriginalDate: local.key(following), in: record, day: local) == inherited.value)
        var single = inherited.value
        single.childIDs = ["riley"]
        record = try EventSchedule.changing(inherited, to: single, scope: .one)
        let retry = try EventSchedule.changing(inherited, to: single, scope: .one)
        #expect(retry.payload == record.payload)
        #expect(EventSchedule.occurrences(on: following, in: record, day: local).first?.value.childIDs == ["riley"])
        #expect(EventSchedule.occurrences(on: start, in: record, day: local).first?.value.childIDs == ["everett"])
        #expect(EventSchedule.occurrences(on: local.adding(7, to: following), in: record, day: local).first?.value.childIDs == ["avery", "riley"])
        record.payload["childIDs"] = "malformed"
        #expect(!CalendarEventValue(payload: record.payload).includes(childID: "everett"))
    }

    @Test(arguments: [("2026-03-07", "2026-03-09", 24.0), ("2026-10-31", "2026-11-02", 26.0)])
    func timedMultiDayEventsRespectCivilTimeAndExclusiveMidnight(_ startKey: String, _ endKey: String, _ hours: Double) throws {
        var value = CalendarEventValue(date: startKey)
        value.allDay = false
        value.minute = 23 * 60
        value.endMinute = 0
        value.endDate = endKey
        let start = try #require(local.date(startKey))
        let end = try #require(local.date(endKey))
        #expect(value.hasValidDates(in: local))
        #expect(value.endingInstant(starting: start, day: local).timeIntervalSince(local.time(on: start, minute: value.minute)) == hours * 3600)
        let record = FamilyRecord(kind: "event", payload: value.payload)
        let first = try #require(EventSchedule.occurrences(on: start, in: record, day: local).first)
        #expect(EventSchedule.occurrences(on: local.adding(-1, to: end), in: record, day: local).map(\.id) == [first.id])
        #expect(EventSchedule.occurrences(on: end, in: record, day: local).isEmpty)
        value.endMinute = 1
        #expect(EventSchedule.occurrences(on: end, in: FamilyRecord(kind: "event", payload: value.payload), day: local).count == 1)
        value.endDate = nil
        #expect(!value.hasValidDates(in: local))
        value.allDay = true
        #expect(value.hasValidDates(in: local))
        value.endDate = local.key(local.adding(-1, to: start))
        #expect(!value.hasValidDates(in: local))
    }

    @Test func eventClocksPreserveRecordedValuesAndDefaultEachMissingEndpoint() {
        let date = "2026-11-23"
        let new = CalendarEventValue(date: date)
        #expect(new.minute == 900 && new.endMinute == 960)

        let noClocks = CalendarEventValue(payload: ["date": date, "allDay": "true"])
        #expect(noClocks.minute == new.minute && noClocks.endMinute == new.endMinute)
        let startOnly = CalendarEventValue(payload: ["date": date, "allDay": "true", "minute": "450"])
        #expect(startOnly.minute == 450 && startOnly.endMinute == new.endMinute)
        let endOnly = CalendarEventValue(payload: ["date": date, "allDay": "true", "endMinute": "0"])
        #expect(endOnly.minute == new.minute && endOnly.endMinute == 0)

        var saved = startOnly
        saved.allDay = false
        saved.endDate = "2026-11-24"
        saved.endMinute = 0
        #expect(CalendarEventValue(payload: saved.payload) == saved)
        let legacy = CalendarEventValue(payload: ["date": date, "allDay": "false"])
        #expect(legacy.minute == 540 && legacy.endMinute == 600)
    }

    @Test func timedEventRequiresStrictlyOrderedInstantsAcrossTheSpringClockGap() throws {
        var event = CalendarEventValue(date: "2026-03-08")
        event.allDay = false
        event.minute = 2 * 60 + 30
        event.endMinute = 3 * 60
        let date = try #require(local.date(event.date))
        let start = local.time(on: date, minute: event.minute)
        #expect(event.endingInstant(starting: date, day: local) == start)
        #expect(!event.hasValidDates(in: local))
        event.endMinute += 1
        #expect(event.hasValidDates(in: local))
        #expect(event.endingInstant(starting: date, day: local).timeIntervalSince(start) == 60)
    }

    @Test func weeklyTimedEventChecksEachEndAgainstItsOwnLocalDayBoundary() throws {
        let chile = FamilyDay(zone: try #require(TimeZone(identifier: "America/Santiago")))
        let firstInstant = try #require(chile.date("2026-09-06"))
        let followingDay = try #require(chile.date("2026-09-07"))
        #expect(chile.calendar.component(.hour, from: firstInstant) == 1)
        #expect(chile.eventTime(on: firstInstant, minute: 30) == firstInstant)
        #expect(chile.eventTime(on: firstInstant, minute: 60) == firstInstant)
        #expect(chile.eventTime(on: firstInstant, minute: 1440) == followingDay)
        #expect(chile.eventDateOffset(from: firstInstant, to: followingDay) == 1)

        var event = CalendarEventValue(date: "2026-08-29")
        event.allDay = false
        event.weekly = true
        event.minute = 22 * 60
        event.endMinute = 30
        event.endDate = "2026-08-30"
        let record = FamilyRecord(kind: "event", payload: event.payload)
        #expect(EventSchedule.occurrences(on: firstInstant, in: record, day: chile).isEmpty)
        let nextSunday = try #require(chile.date("2026-09-13"))
        #expect(EventSchedule.occurrences(on: nextSunday, in: record, day: chile).map(\.originalDate) == ["2026-09-12"])

        event.date = "2026-09-06"
        event.endDate = "2026-09-07"
        let laterStart = FamilyRecord(kind: "event", payload: event.payload)
        let moved = try #require(EventSchedule.value(forOriginalDate: "2026-09-13", in: laterStart, day: chile))
        #expect(moved.endDate == "2026-09-14" && moved.minute == event.minute && moved.endMinute == event.endMinute)
    }

    @Test func monthKeepsTimedEventDotsAndSchoolCapsulesOnTheirLocalDatesAfterAMidnightClockChange() throws {
        let chile = FamilyDay(zone: try #require(TimeZone(identifier: "America/Santiago")))
        let child = child(named: "Everett")
        var visit = CalendarEventValue(date: "2026-09-05")
        visit.title = "Family visit"
        visit.allDay = false
        visit.minute = 22 * 60
        visit.endDate = "2026-09-08"
        visit.endMinute = 7 * 60
        visit.childIDs = [child.id]
        var closure = visit
        closure.title = "School closure"
        closure.category = "closure"
        let month = CalendarMonth(containing: try #require(chile.date(visit.date)), day: chile, children: [child],
                                  records: [visit, closure].map { FamilyRecord(kind: "event", payload: $0.payload) },
                                  filter: "All") { _, _ in DayCustody() }
        let occupied = month.weeks.flatMap(\.days).compactMap { $0 }.filter(\.hasEventDot)
        #expect(occupied.map(\.key) == ["2026-09-05", "2026-09-06", "2026-09-07", "2026-09-08"])
        #expect(month.weeks.flatMap(\.closureLanes).flatMap { $0 }.map(\.columns) == [6...6, 0...2])
    }

}


extension CalendarTests {
    @Test func pendingStayRequestsMatchItsChildrenAndOnlyTheAffectedNightsOrDeparture() throws {
        let day = FamilyDay(zone: .gmt)
        let start = try #require(day.date("2026-11-04"))
        let end = try #require(day.date("2026-11-11"))
        let stay = CustodyStay(parentID: "dad", start: start, end: end, handoffs: [])
        let shared = ["everett", "avery"]
        func request(_ child: String, start: String, end: String) -> FamilyRecord {
            FamilyRecord(kind: "proposal", payload: ["type": "exception", "status": "pending", "child": child, "start": start, "end": end])
        }
        let forSibling = request("avery", start: "2026-10-30", end: "2026-11-04")
        let unrelatedChild = request("riley", start: "2026-11-07", end: "2026-11-07")
        let afterDeparture = request("everett", start: "2026-11-13", end: "2026-11-13")
        var swap = FamilyRecord(kind: "proposal", payload: ["type": "swap", "status": "pending", "child": "riley",
            "childIDs": "[\"riley\",\"avery\"]", "start": "2026-11-01", "returnNight": "2026-11-12"])
        var betweenSwapLegs = swap
        betweenSwapLegs.id = "between"
        betweenSwapLegs.payload["returnNight"] = "2026-11-13"
        let records = [forSibling, unrelatedChild, afterDeparture, swap, betweenSwapLegs]
        let matching = ScheduleRequestScope.pending(in: records, for: stay, children: shared, day: day)
        #expect(Set(matching.map(\.id)) == [forSibling.id, swap.id])
        swap.payload["status"] = "declined"
        #expect(ScheduleRequestScope.pending(in: [swap], for: stay, children: shared, day: day).isEmpty)
    }
}

extension CalendarTests {
    @Test func householdRequestReservationsIncludeBothLegsAndReleaseResolvedDates() throws {
        let day = FamilyDay(zone: .gmt)
        let nights = SwapNights(taking: ["2026-11-27", "2026-12-02"], giving: ["2026-11-25", "2026-12-04"])
        var swap = FamilyRecord(kind: "proposal", payload: try nights.fields(takerID: "P", otherID: "A"))
        swap.payload.merge(["type": "swap", "status": "pending", "child": "Everett", "proposer": "P"]) { _, new in new }
        let pickup = FamilyRecord(kind: "proposal", payload: ["type": "pickup", "status": "pending", "start": "2026-12-12", "child": "Jordon"])
        let overnight = FamilyRecord(kind: "proposal", payload: ["type": "exception", "status": "pending",
                                       "start": "2026-11-26", "end": "2026-11-28", "child": "Julio"])
        let closure = FamilyRecord(kind: "event", payload: ["type": "exception", "category": "closure", "status": "pending", "start": "2026-11-26"])
        let setup = FamilyRecord(kind: "proposal", payload: ["type": "cycle", "status": "pending", "start": "2026-11-26"])
        let records = [swap, pickup, closure, setup]
        #expect(ScheduleRequestScope.dateSummary(for: swap, day: day, locale: Locale(identifier: "en_US")) == "4 days")
        #expect(ScheduleRequestScope.firstOverlap(for: overnight, records: records, day: day)?.date == "2026-11-27")
        #expect(ScheduleRequestScope.firstOverlap(for: pickup, records: records, day: day) == nil)
        #expect(ScheduleRequestScope.pending(on: "2026-11-26", in: records, day: day) == nil)
        #expect(ScheduleRequestScope.pending(on: "2026-12-12", in: records, day: day)?.id == pickup.id)
        for key in nights.taking.union(nights.giving) {
            #expect(ScheduleRequestScope.pending(on: key, in: records, day: day)?.id == swap.id)
            #expect(ScheduleRequestScope.pending(in: records, on: key, children: ["Julio"], day: day).isEmpty)
        }
        for state in ["withdrawn", "declined", "approved"] {
            swap.payload["status"] = state
            #expect(ScheduleRequestScope.firstOverlap(for: overnight, records: [swap], day: day) == nil)
        }
    }

    @Test func compactRequestDateSummaryCountsDatesAcrossBothParentsAndAllChildren() throws {
        let locale = Locale(identifier: "en_US")
        let first = ["2026-11-23", "2026-11-24", "2026-11-27", "2026-12-04", "2026-12-05", "2026-12-06"]
        let second = ["2026-11-25", "2026-11-26", "2026-11-29", "2026-12-11", "2026-12-12", "2026-12-13"]
        let nights = SwapNights(taking: Set(first), giving: Set(second))
        var swap = FamilyRecord(kind: "proposal", payload: try nights.fields(takerID: "Patrick", otherID: "Alexis"))
        swap.payload["type"] = "swap"
        swap.payload["childIDs"] = #"["Everett","Elijah","Jordon","Julio"]"#
        #expect(ScheduleRequestScope.dateSummary(for: swap, day: local, locale: locale) == "12 days")
        #expect(local.swapDateSummary(for: (first + second).sorted(), locale: locale) == "Nov 23 + 11 more")

        // Historical records can repeat a date in one leg or on both sides.
        swap.payload["firstNights"] = String(decoding: try JSONEncoder().encode(first + [first[0], second[0]]), as: UTF8.self)
        #expect(SwapNights(payload: swap.payload) == nil)
        #expect(ScheduleRequestScope.dateSummary(for: swap, day: local, locale: locale) == "12 days")
    }

    @Test func compactRequestDateSummaryHandlesLegacySwapDates() {
        let locale = Locale(identifier: "en_US")
        var swap = FamilyRecord(kind: "proposal", payload: ["type": "swap", "start": "2026-11-30", "returnNight": "2026-12-01"])
        #expect(ScheduleRequestScope.dateSummary(for: swap, day: local, locale: locale) == "2 days")
        #expect(local.swapDateSummary(for: ["2026-11-30", "2026-12-01"], locale: locale) == "Nov 30–Dec 1")
        swap.payload["returnNight"] = "2026-11-30"
        #expect(ScheduleRequestScope.dateSummary(for: swap, day: local, locale: locale) == "Nov 30")
    }

    @Test(arguments: [
        ("exception", "2026-03-07", "2026-03-09", "3 days"),
        ("exception", "2026-11-30", "2026-12-01", "2 days"),
        ("exception", "2026-11-30", "2026-11-30", "Nov 30"),
        ("pickup", "2026-11-30", "2026-12-01", "Nov 30"),
        ("cycle", "2026-11-30", "2026-12-01", "Nov 30")
    ])
    func compactRequestDateSummaryUsesTheAffectedCivilDays(type: String, start: String, end: String, expected: String) {
        let record = FamilyRecord(kind: "proposal", payload: ["type": type, "start": start, "end": end])
        #expect(ScheduleRequestScope.dateSummary(for: record, day: local, locale: Locale(identifier: "en_US")) == expected)
    }

    @Test func compactRequestDateSummaryOmitsIncompleteOrMalformedSwapLegs() {
        let locale = Locale(identifier: "en_US")
        var swap = FamilyRecord(kind: "proposal", payload: ["type": "swap", "start": "2026-11-25"])
        #expect(ScheduleRequestScope.dateSummary(for: swap, day: local, locale: locale).isEmpty)
        swap.payload["returnNight"] = "2026-11-27"
        swap.payload["firstNights"] = #"["2026-11-25"]"#
        #expect(ScheduleRequestScope.dateSummary(for: swap, day: local, locale: locale).isEmpty)
        swap.payload["returnNights"] = "unreadable"
        #expect(ScheduleRequestScope.dateSummary(for: swap, day: local, locale: locale).isEmpty)
        swap.payload["returnNights"] = #"["2026-11-27","invalid-date"]"#
        #expect(ScheduleRequestScope.dateSummary(for: swap, day: local, locale: locale).isEmpty)
    }

    @Test func requestOverviewPrioritizesTheRecipientAndUsesEarliestAffectedNight() throws {
        let day = FamilyDay(zone: .gmt)
        func pickup(_ date: String, _ sender: String) -> FamilyRecord {
            FamilyRecord(kind: "proposal", payload: ["type": "pickup", "status": "pending", "start": date,
                                                       "proposer": sender, "child": "Everett"])
        }
        let sender = "Patrick", recipient = "Alexis"
        var mixed = FamilyRecord(kind: "proposal", payload: ["type": "swap", "status": "pending", "start": "2026-11-15",
                                 "returnNight": "2026-12-10", "replacement": recipient, "returnReplacement": sender,
                                 "proposer": recipient, "child": "Everett"])
        let incoming = pickup("2026-12-02", recipient), outgoing = pickup("2026-11-25", sender)
        let records = [mixed, outgoing, incoming]
        let parents = [CalendarMonthParent(id: sender, name: "Dad", isSelf: true, isSage: false),
                       CalendarMonthParent(id: recipient, name: "Mom", isSelf: false, isSage: true)]
        let ranked = ScheduleRequestScope.sortedPending(in: records, accountID: sender, parents: parents, day: day)
        #expect(ranked.map(\.id) == [mixed.id, incoming.id, outgoing.id])
        let otherViewer = ScheduleRequestScope.sortedPending(in: records, accountID: recipient, parents: parents, day: day)
        #expect(otherViewer.map(\.id) == [outgoing.id, mixed.id, incoming.id])
        #expect(ScheduleRequestScope.direction(for: mixed, accountID: sender, parents: parents) == .incoming(senderID: recipient))
        #expect(ScheduleRequestScope.direction(for: mixed, accountID: recipient, parents: parents) == .outgoing(recipientID: sender))
        // The stamped recipient remains authoritative after a household membership change.
        var historical = incoming
        historical.payload["recipient"] = "previous-parent"
        #expect(ScheduleRequestScope.direction(for: historical, accountID: sender, parents: parents) == .other)
        #expect(ScheduleRequestScope.statusLabel(for: outgoing, parents: parents) == "Waiting for Mom")
        #expect(ScheduleRequestScope.statusLabel(for: mixed, parents: parents) == "Waiting for Dad")
        #expect(ScheduleRequestScope.childIDs(in: mixed) == ["Everett"])
        mixed.payload["childNames"] = "{\"Everett\":\"Ev\"}"
        #expect(ScheduleRequestScope.childNames(for: mixed, children: []) == ["Ev"])
    }
}


extension CalendarTests {
    private func solidBand(_ owner: String) -> CalendarMonth.Band {
        CalendarMonth.Band(leadingOwner: owner, trailingOwner: owner)
    }

    private func monthRotation(exchangingOn key: String, minute: Int?, childID: String = "Everett") throws -> FamilyRecord {
        let date = try #require(local.date(key))
        var cycle = rule(.weekly, on: local.key(local.adding(-7, to: date)))
        cycle.parentA = "Alexis"
        cycle.parentB = "Patrick"
        cycle.handoffMinute = minute
        return FamilyRecord(kind: "proposal", payload: [
            "type": "cycle", "status": "approved", "child": childID, "start": cycle.anchor, "cycle": try cycle.encoded()
        ])
    }

    private func monthDay(_ key: String, records: [FamilyRecord], children: [String] = ["Everett"],
                          devices: [String: CustodyCycle] = [:], display: FamilyDay? = nil) throws -> CalendarMonth.Day {
        let day = display ?? local
        let date = try #require(day.date(key))
        let timeline = CustodyTimeline(records: records, zone: local.calendar.timeZone)
        let month = CalendarMonth(containing: date, day: day, children: children.map(child(named:)), records: records,
                                  filter: "All") { id, date in
            timeline.monthCustody(on: day.key(date), child: id, device: devices[id])
        }
        return try #require(month.weeks.flatMap(\.days).compactMap { $0 }.first { $0.key == key })
    }

    @Test(arguments: [
        ("2026-11-27", 540, "Patrick", "Patrick"),
        ("2026-11-27", 1080, "Alexis", "Alexis"),
        ("2026-11-27", 720, "Alexis", "Patrick"),
        ("2026-11-27", nil, "Patrick", "Patrick"),
        // Local noon falls before the elapsed midpoint in spring and after it in fall.
        ("2026-03-08", 720, "Patrick", "Patrick"),
        ("2026-03-08", 750, "Alexis", "Patrick"),
        ("2026-11-01", 720, "Alexis", "Alexis"),
        ("2026-11-01", 690, "Alexis", "Patrick")
    ] as [(String, Int?, String, String)])
    func monthBandUsesElapsedTimeBetweenScheduleMidnights(key: String, minute: Int?, leading: String, trailing: String) throws {
        let rotation = try monthRotation(exchangingOn: key, minute: minute)
        let day = try monthDay(key, records: [rotation], display: FamilyDay(zone: .gmt))
        let band = try #require(day.sharedBand)
        #expect(band.leadingOwner == leading)
        #expect(band.trailingOwner == trailing)
        #expect(day.overnightOwner == "Patrick")
    }

    @Test func monthGroupsChildrenByDaytimeMajorityEvenWhenTheyHaveTheSameOvernight() throws {
        let key = "2026-11-27"
        let records = try [monthRotation(exchangingOn: key, minute: 540, childID: "Everett"),
                           monthRotation(exchangingOn: key, minute: 1080, childID: "Julio")]
        let all = try monthDay(key, records: records, children: ["Everett", "Julio"])
        #expect(all.overnightOwner == "Patrick")
        #expect(all.isMixedDay)
        #expect(all.sharedBand == nil)
        for (child, expected) in [("Everett", "Patrick"), ("Julio", "Alexis")] {
            let individual = try monthDay(key, records: records, children: [child])
            #expect(!individual.isMixedDay)
            #expect(individual.sharedBand == solidBand(expected))
        }
    }

    @Test func acceptedSwapChangesTheMonthColorAndPendingSwapDoesNot() throws {
        let key = "2026-11-27"
        let rotation = try monthRotation(exchangingOn: key, minute: 540)
        var swap = FamilyRecord(kind: "proposal", payload: [
            "type": "swap", "status": "pending", "child": "Everett", "baseRevision": "1",
            "start": key, "replacement": "Alexis", "returnNight": "2026-12-07", "returnReplacement": "Patrick"
        ])
        let pending = try monthDay(key, records: [rotation, swap])
        #expect(pending.sharedBand == solidBand("Patrick"))
        swap.payload["status"] = "approved"
        let approved = try monthDay(key, records: [rotation, swap])
        #expect(approved.sharedBand == solidBand("Alexis"))
    }

    @Test(arguments: [("pending", "Patrick", "Patrick"), ("approved", "Patrick", "Alexis"),
                      ("approved", "Taylor", "Patrick")])
    func monthUsesAcceptedHandoffChangesForTheIncomingCaregiver(status: String, collector: String, expected: String) throws {
        let key = "2026-11-27"
        let rotation = try monthRotation(exchangingOn: key, minute: 540)
        let pickup = FamilyRecord(kind: "proposal", payload: [
            "type": "pickup", "status": status, "child": "Everett", "start": key,
            "pickupMinute": "1080", "replacement": collector, "baseRevision": "1"
        ])
        let day = try monthDay(key, records: [rotation, pickup])
        #expect(day.sharedBand == solidBand(expected))
    }

    @Test func acceptedOvernightExceptionUsesTheChildsUnderlyingScheduleZone() throws {
        var rotation = rule(.weekly, on: "2026-11-24")
        rotation.zoneID = "Europe/Berlin"
        rotation.parentA = "Alexis"
        rotation.parentB = "Patrick"
        let agreed = FamilyRecord(kind: "proposal", payload: [
            "type": "cycle", "status": "approved", "child": "Everett", "start": rotation.anchor, "cycle": try rotation.encoded()
        ])
        let exception = FamilyRecord(kind: "proposal", payload: [
            "type": "exception", "status": "approved", "child": "Everett", "start": "2026-11-27",
            "replacement": "Patrick", "baseRevision": "1"
        ])
        let pickup = FamilyRecord(kind: "proposal", payload: [
            "type": "pickup", "status": "approved", "child": "Everett", "start": "2026-11-27",
            "replacement": "Patrick", "pickupMinute": "375", "baseRevision": "2"
        ])
        // 06:15 in the family's Chicago time zone is 13:15 in Everett's Berlin schedule.
        let day = try monthDay("2026-11-27", records: [agreed, exception, pickup])
        #expect(day.overnightOwner == "Patrick")
        #expect(day.sharedBand == solidBand("Alexis"))
    }

    @Test(arguments: ["2026-11-27", "2026-12-01"])
    func monthAccumulatesTwoEffectiveHandoffsInsideOneScheduleDay(key: String) throws {
        let berlin = FamilyDay(zone: try #require(TimeZone(identifier: "Europe/Berlin")))
        let date = try #require(berlin.date(key))
        let previous = berlin.key(berlin.adding(-1, to: date))
        var cycle = rule(.custom, on: berlin.key(berlin.adding(-2, to: date)))
        cycle.zoneID = berlin.calendar.timeZone.identifier
        cycle.parentA = "Patrick"
        cycle.parentB = "Alexis"
        cycle.blocks = [CustodyBlock(firstParent: true, days: 1), CustodyBlock(firstParent: false, days: 1)]
        cycle.handoffMinute = 17 * 60 + 30
        let movedPickup = FamilyRecord(kind: "proposal", payload: [
            "type": "pickup", "status": "approved", "child": "Everett", "start": previous,
            "pickupMinute": "1410", "replacement": "Alexis"
        ])
        // 23:30 in Chicago is 06:30 the following day in Berlin. Patrick has
        // midnight to 06:30 and 17:30 to midnight, while Alexis has the intervening 11 hours.
        let delayed = try monthDay(key, records: [movedPickup], devices: ["Everett": cycle])
        #expect(delayed.sharedBand == solidBand("Patrick"))
        let previousDay = try monthDay(previous, records: [movedPickup], devices: ["Everett": cycle])
        #expect(previousDay.overnightOwner == "Alexis")
        #expect(previousDay.sharedBand == solidBand("Patrick"))
        let withoutMove = try monthDay(key, records: [], devices: ["Everett": cycle])
        #expect(withoutMove.sharedBand == solidBand("Alexis"))

        // The next scheduled transfer can occur before the delayed one. Processing those
        // instants in chronological order gives Alexis 06:30 to midnight.
        cycle.handoffMinute = 3 * 60
        cycle.blocks.append(CustodyBlock(firstParent: true, days: 2))
        let reordered = try monthDay(key, records: [movedPickup], devices: ["Everett": cycle])
        #expect(reordered.sharedBand == solidBand("Alexis"))
        let nextKey = berlin.key(berlin.adding(1, to: date))
        let ordinary = try monthDay(nextKey, records: [movedPickup], devices: ["Everett": cycle])
        #expect(ordinary.sharedBand == solidBand("Patrick"))
    }
}

extension CalendarTests {
    private func januaryRotations() throws -> [FamilyRecord] {
        try handoffChildren.map { child in
            var cycle = rule(.custom, on: "2027-01-20")
            cycle.blocks = [.init(firstParent: true, days: 2), .init(firstParent: false, days: 3)]
            cycle.parentA = "Patrick"
            cycle.parentB = "Alexis"
            cycle.handoffMinute = 540
            return .init(kind: "proposal", payload: ["type": "cycle", "status": "approved", "baseRevision": "1",
                 "start": cycle.anchor, "cycle": try cycle.encoded(), "child": child])
        }
    }

    @Test(arguments: [
        (["2027-01-22"], ["2027-01-22"], ["2027-01-23"]),
        (["2027-01-22", "2027-01-23"], ["2027-01-22"], ["2027-01-24"]),
        (["2027-01-23"], [], ["2027-01-23", "2027-01-24"]),
        (["2027-01-22", "2027-01-23", "2027-01-24"], ["2027-01-22", "2027-01-25"], [])
    ])
    func standaloneNightsPersistEveryChangedBoundary(nights: [String], old: [String], new: [String]) throws {
        let records = try januaryRotations()
        let selected = ["Everett", "Julio"]
        let timeline = CustodyTimeline(records: records, zone: local.calendar.timeZone)
        let plan = try timeline.overnightPlan(childIDs: selected, nights: Set(nights), caregiverID: "Patrick")
        for id in selected {
            let transfers = plan.handoffChanges.filter { $0.childID == id }
            #expect(transfers.compactMap { $0.current?.date }.sorted() == old)
            #expect(transfers.compactMap { $0.proposed?.date }.sorted() == new)
            #expect(transfers.compactMap(\.proposed).allSatisfy { $0.minute == 540 })
        }
        var record = FamilyRecord(kind: "proposal", payload: try plan.fields())
        #expect(OvernightPlan(stored: record) == plan)
        record.payload["baseRevision"] = "4"
        for status in ["pending", "declined", "withdrawn", "approved"] {
            record.payload["status"] = status
            let after = CustodyTimeline(records: records + [record], zone: local.calendar.timeZone)
            if status == "pending" { try after.validateOvernightRequest(record) }
            for key in ["2027-01-22", "2027-01-23", "2027-01-24", "2027-01-25"] {
                for id in handoffChildren {
                    let affected = selected.contains(id) && status == "approved"
                    let expectedOwner = affected && nights.contains(key) ? "Patrick" : timeline.agreedOwner(on: key, child: id)
                    #expect(after.agreedOwner(on: key, child: id) == expectedOwner)
                    let count = timeline.handoffs(on: key, childIDs: [id]).count
                        + (affected && new.contains(key) ? 1 : 0) - (affected && old.contains(key) ? 1 : 0)
                    #expect(after.handoffs(on: key, childIDs: [id]).count == count)
                    #expect(after.monthCustody(on: key, child: id).overnightOwner == expectedOwner)
                }
            }
        }
    }

    @Test func standaloneNightsRespectChildReservationsAndAgreedTransportChanges() throws {
        let records = try januaryRotations()
        let timeline = CustodyTimeline(records: records, zone: local.calendar.timeZone)
        let plan = try timeline.overnightPlan(childIDs: ["Julio"], nights: ["2027-01-22"], caregiverID: "Patrick")
        var request = FamilyRecord(kind: "proposal", payload: try plan.fields())
        request.payload["status"] = "pending"

        let pending = CustodyTimeline(records: records + [request], zone: local.calendar.timeZone)
        _ = try pending.overnightPlan(childIDs: ["Everett"], nights: ["2027-01-22"], caregiverID: "Patrick")
        #expect(throws: OvernightPlanIssue.self) {
            _ = try pending.overnightPlan(childIDs: ["Julio"], nights: ["2027-01-22"], caregiverID: "Patrick")
        }

        let original = try #require(timeline.handoffs(on: "2027-01-22", childIDs: ["Julio"]).first)
        var proposed = original.current
        proposed.minute = 620
        proposed.actorID = "Morgan"
        proposed.location = "School"
        var edit = FamilyRecord(kind: "proposal", payload: try original.proposalFields(proposed: proposed, children: ["Julio"]))
        edit.payload["status"] = "approved"
        edit.payload["baseRevision"] = "4"
        let updated = CustodyTimeline(records: records + [request, edit], zone: local.calendar.timeZone)
        #expect(throws: WeekError.self) { try updated.validateOvernightRequest(request) }
        let revised = try updated.overnightPlan(childIDs: ["Julio"], nights: ["2027-01-22"], caregiverID: "Patrick", excluding: request.id)
        let moved = try #require(revised.handoffChanges.first?.proposed)
        #expect(moved.date == "2027-01-23" && moved.minute == 620 && moved.actor == "Morgan" && moved.location == "School")
    }
}

extension CalendarTests {
    @Test func standaloneOvernightSeparatedDatesUseLocalMidnightsAndRecordedTransport() throws {
        var cycle = rule(.custom, on: "2026-01-01")
        cycle.blocks = [.init(firstParent: false, days: 7)]
        cycle.handoffMinute = nil
        // This arrangement records the transporting adult without a scheduled clock time.
        cycle.handlingParentID = "A"
        cycle.handoffLocation = "Library"
        let child = "Julio"
        var agreement = FamilyRecord(kind: "proposal", payload: ["type": "cycle", "status": "approved", "baseRevision": "1",
            "start": cycle.anchor, "cycle": try cycle.encoded(), "child": child])
        let timeline = CustodyTimeline(records: [agreement], zone: local.calendar.timeZone)
        let nights = ["2026-12-31", "2027-01-01", "2027-03-14", "2027-11-07"]
        let plan = try timeline.overnightPlan(childIDs: [child], nights: Set(nights), caregiverID: "A")
        #expect(plan.dates == nights)
        let turns = plan.handoffChanges.compactMap(\.proposed)
        #expect(turns.map(\.date) == ["2026-12-31", "2027-01-02", "2027-03-14", "2027-03-15", "2027-11-07", "2027-11-08"])
        #expect(turns.map(\.direction) == ["pickup", "dropoff", "pickup", "dropoff", "pickup", "dropoff"])
        #expect(turns.allSatisfy { $0.minute == nil && $0.actor == "A" && $0.location == "Library" })

        cycle.handlingParentID = nil
        agreement.payload["cycle"] = try cycle.encoded()
        let unscheduledTransport = CustodyTimeline(records: [agreement], zone: local.calendar.timeZone)
        let withoutPickups = try unscheduledTransport.overnightPlan(childIDs: [child], nights: Set(nights), caregiverID: "A")
        #expect(withoutPickups.handoffChanges.isEmpty)
        #expect(throws: OvernightPlanIssue.self) {
            _ = try unscheduledTransport.overnightPlan(childIDs: [child, "Everett"], nights: Set(nights), caregiverID: "A")
        }
        #expect(throws: OvernightPlanIssue.self) {
            _ = try unscheduledTransport.overnightPlan(childIDs: [child], nights: Set(nights), caregiverID: "B")
        }
    }

    @Test func acceptedStandaloneTransportsCanBeEditedOrMovedBackWithoutLosingTheirIdentity() throws {
        let records = try januaryRotations()
        let original = CustodyTimeline(records: records, zone: local.calendar.timeZone)
        let child = "Everett"
        let friday = "2027-01-22"
        let initial = try original.overnightPlan(childIDs: [child], nights: [friday], caregiverID: "Patrick")
        var edit = FamilyRecord(kind: "proposal", payload: try initial.fields())
        edit.payload["status"] = "approved"
        edit.payload["baseRevision"] = "4"
        let after = CustodyTimeline(records: records + [edit], zone: local.calendar.timeZone)
        let undo = try after.overnightPlan(childIDs: [child], nights: [friday], caregiverID: "Alexis")
        #expect(undo.handoffChanges.first?.current?.date == "2027-01-23")
        #expect(undo.handoffChanges.first?.proposed?.date == friday)
        #expect(undo.handoffChanges.first?.proposed?.reference == initial.handoffChanges.first?.current?.reference)
        var restored = FamilyRecord(kind: "proposal", payload: try undo.fields())
        restored.payload["status"] = "approved"
        restored.payload["baseRevision"] = "5"
        let final = CustodyTimeline(records: records + [edit, restored], zone: local.calendar.timeZone)
        let pickup = try #require(final.handoffs(on: friday, childIDs: handoffChildren).first)
        #expect(pickup.childIDs == handoffChildren)
        #expect(final.handoffs(on: "2027-01-23", childIDs: [child]).isEmpty)
        var updated = pickup.current
        updated.minute = 600
        let proposal = FamilyRecord(kind: "proposal", payload: try pickup.proposalFields(proposed: updated, children: [child]))
        try final.validateHandoffRequest(proposal)
    }
}

extension CalendarTests {
    @Test func standaloneOvernightUpdatesTheFirstKnownPickupByOccurrence() throws {
        var rotation = rule(.custom, on: "2027-01-20")
        rotation.blocks = [.init(firstParent: false, days: 4)]
        rotation.initialPickupMinute = 580
        rotation.initialPickupLocation = "School"
        rotation.handoffMinute = 600
        let approved = FamilyRecord(kind: "proposal", payload: ["type": "cycle", "status": "approved", "child": "E",
            "start": rotation.anchor, "baseRevision": "0", "cycle": try rotation.encoded()])
        let timeline = CustodyTimeline(records: [approved], zone: local.calendar.timeZone)
        let plan = try timeline.overnightPlan(childIDs: ["E"], nights: [rotation.anchor], caregiverID: "A")
        let first = try #require(plan.handoffChanges.first { $0.current?.anchor == rotation.anchor })
        #expect(first.current?.destination == "B" && first.proposed?.destination == "A")
        #expect(first.proposed?.source == nil && first.proposed?.minute == 580)
        var accepted = FamilyRecord(kind: "proposal", payload: try plan.fields())
        accepted.payload["status"] = "approved"
        accepted.payload["baseRevision"] = "1"
        let after = CustodyTimeline(records: [approved, accepted], zone: local.calendar.timeZone)
        let pickups = after.handoffs(on: rotation.anchor, childIDs: ["E"])
        #expect(pickups.count == 1 && pickups.first?.current.actorID == "A" && pickups.first?.current.location == "School")
    }
}

extension CalendarTests {
    @Test func standaloneRetryConfirmsRebasedTermsOnlyForTheCorrectActor() throws {
        let agreed = CustodyTimeline(records: try januaryRotations(), zone: local.calendar.timeZone)
        let plan = try agreed.overnightPlan(childIDs: ["Everett", "Julio"], nights: ["2027-01-22"], caregiverID: "Patrick")
        var attempt = FamilyRecord(kind: "proposal", payload: try plan.fields())
        attempt.payload.merge(["status": "pending", "proposer": "Patrick", "baseRevision": "4"]) { _, new in new }
        var receipt = attempt
        receipt.author = "Patrick"
        receipt.revision = 1
        receipt.payload["recipient"] = "Alexis"
        receipt.payload["baseRevision"] = "5"
        #expect(receipt.confirmsProposalWrite(attempt, by: "Patrick"))
        #expect(!receipt.confirmsProposalWrite(attempt, by: "Alexis"))
        var decision = receipt
        decision.payload["status"] = "approved"
        var accepted = decision
        accepted.revision = 2
        accepted.payload["baseRevision"] = "6"
        #expect(accepted.confirmsProposalWrite(decision, by: "Alexis"))
        #expect(!accepted.confirmsProposalWrite(decision, by: "Patrick"))
        attempt.payload["replacement"] = "Alexis"
        #expect(!receipt.confirmsProposalWrite(attempt, by: "Patrick"))
        decision.payload["status"] = "declined"
        #expect(!accepted.confirmsProposalWrite(decision, by: "Alexis"))
    }
}

extension CalendarTests {
    @Test func acceptedStandaloneOvernightKeepsDayStayAndNextHandoffInTheSameChildScope() throws {
        let records = try januaryRotations(), selected = ["Everett", "Julio"], siblings = ["Elijah", "Jordon"]
        let agreed = CustodyTimeline(records: records, zone: local.calendar.timeZone)
        let plan = try agreed.overnightPlan(childIDs: selected, nights: ["2027-01-22"], caregiverID: "Patrick")
        var record = FamilyRecord(kind: "proposal", payload: try plan.fields())
        record.payload["status"] = "approved"
        record.payload["baseRevision"] = "4"
        let timeline = CustodyTimeline(records: records + [record], zone: local.calendar.timeZone)
        let children = handoffChildren.map(child(named:))
        let friday = timeline.familyStays(on: "2027-01-22", children: children) { _ in nil }
        #expect(friday.count == 2)
        let extended = try #require(friday.first { $0.stay.parentID == "Patrick" })
        let unchanged = try #require(friday.first { $0.stay.parentID == "Alexis" })
        #expect(extended.children.map(\.id) == selected && extended.dayHandoff == nil)
        #expect(unchanged.children.map(\.id) == siblings && unchanged.dayHandoff?.collectorID == "Alexis")
        #expect(local.key(try #require(extended.stay.end)) == "2027-01-22")
        #expect(extended.pickups.contains { local.key($0.pickup.time) == "2027-01-23" && $0.pickup.parentID == "Alexis" })
        let saturday = timeline.familyStays(on: "2027-01-23", children: children) { _ in nil }
        let receiving = try #require(saturday.first { $0.children.map(\.id) == selected })
        #expect(receiving.dayHandoff?.sourceID == "Patrick" && receiving.dayHandoff?.collectorID == "Alexis")
        let now = try #require(local.date("2027-01-21"))
        let nextSelected = timeline.nextHandoffs(after: "2027-01-21", childIDs: handoffChildren, including: Set(selected), now: now)
        let nextSiblings = timeline.nextHandoffs(after: "2027-01-21", childIDs: handoffChildren, including: Set(siblings), now: now)
        #expect(nextSelected.count == 1 && nextSelected[0].childIDs == selected && nextSelected[0].current.date == "2027-01-23")
        #expect(nextSiblings.count == 1 && nextSiblings[0].childIDs == siblings && nextSiblings[0].current.date == "2027-01-22")
    }
}
