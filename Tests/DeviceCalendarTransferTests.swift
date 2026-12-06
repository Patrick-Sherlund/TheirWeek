import Foundation
import Testing
@testable import TheirWeek

@MainActor
struct DeviceCalendarTransferTests {
    private let localAuthor = DeviceCalendarSource.author

    private func destination(account: String = UUID().uuidString.lowercased(), family: String = UUID().uuidString.lowercased(),
                             generation: Int = 1) -> DeviceCalendarDestination {
        let member = FamilyMember(id: account, memberID: UUID().uuidString.lowercased(), familyID: family,
                                  name: "Test parent", role: "parent", familyName: "School calendar", zone: "America/Chicago")
        return DeviceCalendarDestination(service: "loopback", account: account, family: family, generation: generation, parents: [member])
    }

    private func record(_ kind: String, _ payload: [String:String]) -> FamilyRecord {
        var record = FamilyRecord(kind: kind, payload: payload)
        record.author = localAuthor
        record.revision = 1
        return record
    }

    private func source() throws -> DeviceCalendarSource {
        let children = ["Ada", "Ben", "Cleo", "Dee"].map { record("child", ["name": $0]) }
        let refs = String(decoding: try JSONEncoder().encode(children.map(\.id)), as: UTF8.self)
        let events = ["Thanksgiving Break", "Thanksgiving"].map {
            record("event", ["title": $0, "date":"2026-11-26", "child": children[0].id, "childIDs": refs])
        }
        return DeviceCalendarSource(records: children + events)
    }

    private func temporaryStorage() throws -> (SnapshotStore, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return (try SnapshotStore(directory: directory), directory)
    }

    @Test func reopeningReviewAndRetryingImportPreserveSixRecordsAndFourChildAssociations() async throws {
        let (storage, dir) = try temporaryStorage()
        defer { try? FileManager.default.removeItem(at: dir) }
        let family = destination()
        try storage.save(try source().records, for: "local")
        let original = try #require(try storage.load("local", as: [FamilyRecord].self))
        let source = DeviceCalendarSource(records: original)
        let first = DeviceCalendarTransfer(storage: storage)
        let review = try #require(try first.review(source: source, destination: family))
        #expect(review.items.count == 6)
        let children = Set(review.items.filter { $0.kind == .child }.map(\.id))
        #expect(children.count == 4)
        let events = review.items.filter { $0.kind == .event }
        #expect(Set(events.map(\.title)) == ["Thanksgiving Break","Thanksgiving"])
        #expect(events.allSatisfy { $0.requiredChildIDs == children && $0.unsupportedReason == nil })
        let reopened = DeviceCalendarTransfer(storage: try SnapshotStore(directory: dir))
        let later = try #require(try reopened.review(source: source, destination: family))
        #expect(later.items == review.items)
        #expect(later.items.allSatisfy { !$0.isImported })
        // Opening the inventory leaves the source available until a parent confirms an import.
        #expect(try reopened.review(source: source, destination: destination()) != nil)
        var serverIDs = Set<String>()
        var requests: [String] = []
        let all = Set(review.items.map(\.id))
        await #expect(throws: WeekError.self) {
            try await reopened.commit(later, selected: all, current: { try reopened.review(source: source, destination: family) }) { row in
                requests.append(row.id)
                serverIDs.insert(row.id)
                if row.kind == .event { throw WeekError("Lost response after the first event committed.") }
            }
        }
        let resume = DeviceCalendarTransfer(storage: try SnapshotStore(directory: dir))
        #expect(try resume.review(source: source, destination: destination()) == nil)
        let partial = try #require(try resume.review(source: source, destination: family))
        #expect(Set(partial.items.filter(\.isImported).map(\.id)) == children)
        let current = { try resume.review(source: source, destination: family) }
        try await resume.commit(partial, selected: all, current: current) { row in
            requests.append(row.id)
            serverIDs.insert(row.id)
        }
        #expect(requests.count == 7 && serverIDs == all)
        let completed = try #require(try current())
        let allImported = completed.items.allSatisfy { $0.isImported }
        #expect(allImported)
        try await resume.commit(completed, selected: all, current: current) { _ in Issue.record("Completed record was sent twice.") }
        #expect(try storage.load("local", as: [FamilyRecord].self) == original)
    }

    @Test func existingImportReceiptKeepsCompletedRecordsAndFamilyOwnership() throws {
        struct LegacyReceipt: Encodable {
            let owner: String
            let deferred: Set<String>
            let imported: Set<String>
        }
        let (storage, dir) = try temporaryStorage()
        defer { try? FileManager.default.removeItem(at: dir) }
        let family = destination()
        let source = try source()
        let child = try #require(source.records.first { $0.kind == "child" })
        let legacy = LegacyReceipt(owner: family.owner, deferred: [family.owner], imported: [child.id])
        try storage.save(legacy, for: "device-calendar-transfer-v1")

        let transfer = DeviceCalendarTransfer(storage: storage)
        let review = try #require(try transfer.review(source: source, destination: family))
        #expect(review.items.filter(\.isImported).map(\.id) == [child.id])
        #expect(try transfer.review(source: source, destination: destination()) == nil)
    }

    @Test func validationRejectsMissingConsentDependenciesAndChangesToAudienceOrSource() async throws {
        let (storage, dir) = try temporaryStorage()
        defer { try? FileManager.default.removeItem(at: dir) }
        let transfer = DeviceCalendarTransfer(storage: storage)
        let source = try source()
        let family = destination()
        let review = try #require(try transfer.review(source: source, destination: family))
        let event = try #require(review.items.first { $0.kind == .event })
        let current = { try transfer.review(source: source, destination: family) }
        await #expect(throws: WeekError.self) {
            try await transfer.commit(review, selected: [event.id], current: current) { _ in Issue.record("Child disclosure was bypassed.") }
        }
        let different = DeviceCalendarDestination(service: family.service, account: family.account, family: family.family,
                                                   generation: family.generation, parents: family.parents + destination().parents)
        await #expect(throws: WeekError.self) {
            try await transfer.commit(review, selected: [event.id], current: {
                try transfer.review(source: source, destination: different)
            }) { _ in Issue.record("Audience changed.") }
        }
        let children = source.records.filter { $0.kind == "child" }
        var edited = source
        edited.records[0].payload["name"] = "An updated name"
        await #expect(throws: WeekError.self) {
            try await transfer.commit(review, selected: [children[0].id], current: {
                try transfer.review(source: edited, destination: family)
            }) { _ in Issue.record("Unreviewed source changed.") }
        }
        #expect(try transfer.review(source: source, destination: destination()) != nil)
    }

    @Test func interruptionAndConcurrentConfirmationCannotSwitchFamiliesOrDoubleSubmit() async throws {
        let (storage, dir) = try temporaryStorage()
        defer { try? FileManager.default.removeItem(at: dir) }
        let transfer = DeviceCalendarTransfer(storage: storage)
        let source = try source()
        let family = destination()
        let other = destination()
        var active = family
        let current = { try transfer.review(source: source, destination: active) }
        let review = try #require(try current())
        let ids = Set(review.items.map(\.id))
        var writes = 0
        await #expect(throws: WeekError.self) {
            try await transfer.commit(review, selected: ids, current: current) { _ in
                writes += 1
                do {
                    try await transfer.commit(review, selected: ids, current: current) { _ in Issue.record("Concurrent import started.") }
                    Issue.record("Concurrent confirmation was accepted.")
                } catch is WeekError {
                    active = other
                }
            }
        }
        #expect(writes == 1)
        #expect(try current() == nil)
        active = family
        let pending = try #require(try current())
        #expect(pending.items.filter(\.isImported).count == 1)
    }

    @Test func recurringEventsRequireChildrenFromEditedOccurrences() throws {
        var source = try source()
        let children = source.records.filter { $0.kind == "child" }
        var event = record("event", ["title":"Weekly music", "date":"2026-11-19", "repeat":"weekly", "child":children[0].id])
        var change = CalendarEventValue(date:"2026-11-26")
        change.title = "Joint music lesson"
        change.childIDs = [children[1].id, children[2].id]
        event.payload["one.2026-11-26"] = String(decoding: try JSONEncoder().encode(change), as: UTF8.self)
        event.payload["one.2026-12-03"] = "deleted"
        source.records.append(event)
        let item = try #require(source.inventory(for: destination()).first { $0.id == event.id })
        #expect(item.unsupportedReason == nil)
        #expect(item.requiredChildIDs == Set(children.prefix(3).map(\.id)))
        source.records[source.records.count - 1].payload["after.2026-12-10"] = "{unexpected}"
        #expect(source.inventory(for: destination()).first { $0.id == event.id }?.unsupportedReason != nil)
    }

    @Test func deviceEventAdultAssignmentsMustBeMatchedInTheDestinationFamily() throws {
        var details = CalendarEventValue(date: "2026-11-26")
        details.title = "Music lesson"
        details.setResponsibleAdults([UUID().uuidString, UUID().uuidString])
        let assigned = record("event", details.payload)
        var override = record("event", ["title": "Weekly music", "date": "2026-11-19", "repeat": "weekly"])
        override.payload["one.2026-11-26"] = String(decoding: try JSONEncoder().encode(details), as: UTF8.self)
        let items = DeviceCalendarSource(records: [assigned, override]).inventory(for: destination())
        #expect(items.count == 2)
        #expect(items.allSatisfy { $0.unsupportedReason?.contains("responsible adults") == true })
    }

    @Test func confirmedPrivateDraftsRemainRecoverableForTheirOwner() async throws {
        let (storage, dir) = try temporaryStorage()
        defer { try? FileManager.default.removeItem(at: dir) }
        let transfer = DeviceCalendarTransfer(storage: storage)
        let family = destination()
        let child = record("child", ["name":"Test child"])
        let draft = ScheduleDraft(dateKey:"2026-11-26", zoneID:"America/Chicago", childID:child.id)
        let contact = CoParentContact(firstName: "Jo", lastName: "Parent", destination: "jo@example.com")
        let source = DeviceCalendarSource(records: [child], contact: contact, rotations: [child.id: draft])
        var savedContact: CoParentContact?
        var applied: [String:ScheduleDraft] = [:]
        let current = { try transfer.review(source: source, destination: family, savedContact: savedContact, applied: applied) }
        let initial = try #require(try current())
        try await transfer.commit(initial, selected: Set(initial.items.map(\.id)), current: current) { row in
            switch row.kind {
            case .contact: savedContact = contact
            case .rotation: applied[child.id] = draft
            default: break
            }
        }
        #expect(try current()?.items.allSatisfy(\.isImported) == true)
        // Signing out purges private account-scoped drafts. Only this family can recover the original.
        savedContact = nil
        applied = [:]
        let recoverable = try #require(try current())
        #expect(Set(recoverable.items.filter { !$0.isImported }.map(\.kind)) == [.contact, .rotation])
        #expect(try transfer.review(source: source, destination: destination()) == nil)
        #expect(source.contact == contact && source.rotations[child.id] == draft)
    }

    @Test func fixtureAccountCachesUnsupportedItemsAndPrivateDrafts() throws {
        let (storage, dir) = try temporaryStorage()
        defer { try? FileManager.default.removeItem(at: dir) }
        let transfer = DeviceCalendarTransfer(storage: storage)
        let family = destination()
        var source = try source()
        let child = source.records[0]
        var preview = record("event", ["title":"Anotha break", "date":"2026-11-26"])
        preview.author = UUID().uuidString
        var cached = record("event", ["title":"Other family's event", "date":"2026-11-26"])
        cached.familyID = UUID().uuidString
        source.records.append(contentsOf: [preview, cached, record("meal", ["title":"Lunch"]),
                       record("event", ["title":"Lost child", "date":"2026-11-26", "child":UUID().uuidString])])
        source.contact = CoParentContact(firstName: "Alex", lastName: "Parent", destination: "alex@example.com")
        source.rotations[child.id] = ScheduleDraft(dateKey:"2026-11-23", zoneID:"America/Chicago", childID:child.id)
        let review = try #require(try transfer.review(source: source, destination: family))
        #expect(!review.items.contains { $0.id == cached.id || $0.id == preview.id })
        #expect(review.items.filter { $0.unsupportedReason != nil }.count == 2)
        #expect(review.items.first { $0.kind == .rotation }?.requiredChildIDs == [child.id])
        #expect(review.items.first { $0.kind == .contact }?.title == "Alex")
        let newerContact = CoParentContact(firstName: "Jo", lastName: "Parent", destination: "jo@example.com")
        let conflict = try #require(try transfer.review(source: source, destination: family, savedContact: newerContact))
        #expect(conflict.items.first { $0.kind == .contact }?.unsupportedReason != nil)
    }
}
