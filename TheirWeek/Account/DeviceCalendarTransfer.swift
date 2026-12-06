import Foundation

enum DeviceCalendarKind: String, CaseIterable {
    case child, event, contact, rotation, other
}

struct DeviceCalendarItem: Identifiable, Equatable {
    let id: String
    let kind: DeviceCalendarKind
    let title: String
    let detail: String
    let requiredChildIDs: Set<String>
    var unsupportedReason: String?
    var isImported = false
    fileprivate var content: DeviceCalendarContent
}

private enum DeviceCalendarContent: Equatable {
    case record(FamilyRecord)
    case contact(CoParentContact)
    case rotation(ScheduleDraft)
    case unsupported
}

struct DeviceCalendarDestination: Equatable {
    let service: String
    let account: String
    let family: String
    let generation: Int
    let parents: [FamilyMember]
    var accountEmail: String?
    // Compare the authorization and labels actually reviewed. An avatar refresh does not
    // change who may read the imported calendar.
    func hasAudience(_ members: [FamilyMember]) -> Bool {
        func identity(_ member: FamilyMember) -> [String] {
            [member.id, member.memberID, member.familyID, member.role, member.displayName, member.familyName, member.zone]
        }
        return parents.map(identity) == members.map(identity)
    }
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.owner == rhs.owner && lhs.generation == rhs.generation && lhs.accountEmail == rhs.accountEmail && lhs.hasAudience(rhs.parents)
    }
    var owner: String { [service, account, family].joined(separator: "/") }
    var familyName: String { parents.first?.familyName ?? "" }
    var zone: TimeZone { TimeZone(identifier: parents.first?.zone ?? "") ?? .current }
}

struct DeviceCalendarReview {
    let items: [DeviceCalendarItem]
    fileprivate let destination: DeviceCalendarDestination
    var familyName: String { destination.familyName }
    var accountLabel: String {
        if let email = destination.accountEmail, !email.isEmpty { return email }
        let name = destination.parents.first { $0.id == destination.account }?.displayName ?? "Parent"
        return name + " · " + destination.account
    }
    var parentNames: [String] {
        destination.parents.map { parent in
            parent.pickerName(in: destination.parents)
        }
    }
}

struct DeviceCalendarSource {
    // The local author used by published installations. QA workspaces have a different author and directory.
    static let author = "00000000-0000-4000-8000-000000000001"
    static let scope = author + "|personal"
    var records: [FamilyRecord]
    var contact: CoParentContact?
    var rotations: [String: ScheduleDraft] = [:]
    var unfinishedRotation: ScheduleDraft?
    var unfinishedSetupChildren: [String]?

    func inventory(for destination: DeviceCalendarDestination) -> [DeviceCalendarItem] {
        let owned = records.filter { $0.familyID.isEmpty && $0.author == Self.author }
        // Keep the same IDs when creating the shared child and event. This preserves sibling
        // assignments on the base event and on individual recurring-event overrides.
        let children = owned.filter { $0.kind == "child" && UUID(uuidString: $0.id) != nil }
        let roster = children.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }.map(CustodySetupChild.init)
        let names = roster.reduce(into: [String:String]()) { $0[$1.id] = $1.pickerName(in: roster) }
        let duplicateIDs = Set(Dictionary(grouping: owned, by: \.id).filter { $0.value.count > 1 }.keys)
        var result: [DeviceCalendarItem] = []
        for (index, original) in owned.enumerated() {
            let title = original.kind == "child" ? CustodySetupChild(original).pickerName(in: roster) :
                original.payload["title"] ?? original.kind.capitalized
            var item = DeviceCalendarItem(id: original.id, kind: DeviceCalendarKind(rawValue: original.kind) ?? .other,
                                          title: title, detail: "", requiredChildIDs: [], content: .unsupported)
            var record = original
            record.familyID = destination.family
            record.revision = 0
            if duplicateIDs.contains(record.id) || UUID(uuidString: record.id) == nil {
                item = DeviceCalendarItem(id: "invalid-\(index)", kind: item.kind, title: title, detail: "",
                                          requiredChildIDs: [], unsupportedReason: "The saved record has an invalid identifier.", content: .unsupported)
            } else if !record.recipients.isEmpty || record.variants != nil || record.authorMembershipID != nil {
                item.unsupportedReason = "This item includes sharing or media information that cannot be copied."
            } else {
                switch record.kind {
                case "child":
                    if let name = record.payload["name"], !name.trimmed.isEmpty, name.count <= 100 {
                        item.content = .record(record)
                    } else { item.unsupportedReason = "A valid saved child name is required." }
                case "event":
                    do {
                        let ids = try Self.eventChildIDs(in: record, names: names, zone: destination.zone)
                        let association = ids.isEmpty ? "Family-wide" : ids.compactMap { names[$0] }.sorted().joined(separator: ", ")
                        item = DeviceCalendarItem(id: record.id, kind: .event, title: title,
                            detail: [record.payload["date"] ?? "", association].joined(separator: " · "),
                            requiredChildIDs: ids, content: .record(record))
                    } catch { item.unsupportedReason = error.localizedDescription }
                default:
                    item.unsupportedReason = "This type of record cannot be copied into a family calendar."
                }
            }
            result.append(item)
        }
        if let contact {
            result.append(DeviceCalendarItem(id: "device-contact", kind: .contact,
                          title: PersonNameInput.givenName(firstName: contact.firstName) ?? "Co-parent",
                          detail: contact.destination, requiredChildIDs: [],
                          unsupportedReason: contact.valid ? nil : "This contact needs a complete name and email address.",
                          content: .contact(contact)))
        }
        for (childID, saved) in rotations.sorted(by: { $0.key < $1.key }) {
            var draft = saved
            let children = names[childID].map { [$0] } ?? []
            var issue: String?
            if childID.isEmpty || childID != draft.childID || children.isEmpty {
                issue = "This rotation has no matching saved child."
            } else if draft.shareAttempt != nil || !draft.isValidForSetup || draft.zoneID != destination.zone.identifier {
                issue = "Review this rotation and its time zone before setting up a shared schedule."
            } else if let adult = draft.handlingParentID {
                if adult == Self.author { draft.handlingParentID = destination.account }
                else { issue = "This rotation refers to a caregiver whose account cannot be identified." }
            }
            result.append(DeviceCalendarItem(id: "rotation-" + childID, kind: .rotation,
                title: saved.pattern.rawValue + " rotation", detail: children.first ?? "On-device schedule",
                requiredChildIDs: childID.isEmpty ? [] : [childID], unsupportedReason: issue, content: .rotation(draft)))
        }
        if let unfinishedRotation {
            result.append(DeviceCalendarItem(id: "unfinished-rotation", kind: .rotation, title: "Unfinished rotation",
                          detail: names[unfinishedRotation.childID] ?? unfinishedRotation.pattern.rawValue,
                          requiredChildIDs: [], unsupportedReason: "Only saved rotations can be copied.", content: .unsupported))
        }
        if let unfinishedSetupChildren {
            result.append(DeviceCalendarItem(id: "unfinished-setup", kind: .rotation, title: "Unfinished schedule setup",
                          detail: unfinishedSetupChildren.joined(separator: ", "), requiredChildIDs: [],
                          unsupportedReason: "Only saved rotations can be copied.", content: .unsupported))
        }
        let supportedChildren = Set(result.filter { $0.kind == .child && $0.unsupportedReason == nil }.map(\.id))
        for index in result.indices where !result[index].requiredChildIDs.isSubset(of: supportedChildren) {
            result[index].unsupportedReason = "One of the assigned children cannot be copied."
        }
        return result
    }

    private static func eventChildIDs(in record: FamilyRecord, names: [String:String], zone: TimeZone) throws -> Set<String> {
        var ids = Set<String>()
        let day = FamilyDay(zone: zone)
        let malformed = WeekError("This event has dates or child assignments that cannot be copied.")
        func check(_ value: CalendarEventValue) throws {
            guard !value.title.trimmed.isEmpty, value.hasValidDates(in: day) else { throw malformed }
            if let children = value.childIDs {
                guard !children.isEmpty, Set(children).count == children.count, children.allSatisfy({ names[$0] != nil }) else { throw malformed }
                ids.formUnion(children)
            }
            guard value.assignedAdultIDs.isEmpty else {
                throw WeekError("Match the responsible adults to members of this family before copying this event.")
            }
        }
        let payload = record.payload
        if let allDay = payload["allDay"], !["true", "false"].contains(allDay) { throw malformed }
        if let repeatRule = payload["repeat"], !["none", "weekly"].contains(repeatRule) { throw malformed }
        if let anchor = payload["originalDate"], day.date(anchor) == nil { throw malformed }
        for clock in ["minute", "endMinute"] {
            if let raw = payload[clock], Int(raw) == nil { throw malformed }
        }
        if let childIDs = payload["childIDs"] {
            guard let parsed = try? JSONDecoder().decode([String].self, from: Data(childIDs.utf8)),
                  payload["child"] == nil || payload["child"] == parsed.first else { throw malformed }
        }
        if let adultIDs = payload["responsibleAdultIDs"],
           (try? JSONDecoder().decode([String].self, from: Data(adultIDs.utf8))) == nil {
            throw WeekError("The saved responsible adult selection cannot be read.")
        }
        try check(CalendarEventValue(payload: payload))
        for (key, raw) in payload where key.hasPrefix("one.") || key.hasPrefix("after.") {
            let boundary = key.dropFirst(key.hasPrefix("one.") ? 4 : 6)
            guard day.date(String(boundary)) != nil else { throw malformed }
            if raw == "deleted" { continue }
            guard let override = EventSchedule.decode(raw) else { throw malformed }
            try check(override)
        }
        return ids
    }
}

private struct DeviceCalendarReceipt: Codable {
    var owner: String?
    // Keep the v1 receipt readable by releases that offered an import during setup.
    var deferred: Set<String> = []
    var imported: Set<String> = []
}

@MainActor
final class DeviceCalendarTransfer {
    private static let key = "device-calendar-transfer-v1"
    private let storage: SnapshotStore?
    private var active = false

    init(storage: SnapshotStore?) { self.storage = storage }

    private func ledger() throws -> DeviceCalendarReceipt {
        guard let storage else { throw WeekError("Unlock this iPhone and reopen the calendar review.") }
        return try storage.load(Self.key, as: DeviceCalendarReceipt.self) ?? DeviceCalendarReceipt()
    }

    private func persist(_ receipt: DeviceCalendarReceipt) throws {
        guard let storage else { throw WeekError("Unlock this iPhone and try again.") }
        try storage.save(receipt, for: Self.key)
    }

    func review(source: DeviceCalendarSource, destination: DeviceCalendarDestination,
                savedContact: CoParentContact? = nil, applied: [String:ScheduleDraft] = [:]) throws -> DeviceCalendarReview? {
        let receipt = try ledger()
        guard receipt.owner == nil || receipt.owner == destination.owner else { return nil }
        var items = source.inventory(for: destination)
        guard !items.isEmpty else { return nil }
        for index in items.indices {
            let received = receipt.imported.contains(items[index].id)
            switch items[index].content {
            case .contact(let contact):
                // Sign Out clears account-scoped private drafts. Its owner may explicitly restore a copy.
                items[index].isImported = received && savedContact != nil
                if let savedContact, savedContact != contact, !received {
                    items[index].unsupportedReason = "An invitation contact is already saved for this family."
                }
            case .rotation(let draft):
                items[index].isImported = received && applied[draft.childID] != nil
                if let existing = applied[draft.childID], existing != draft, !received {
                    items[index].unsupportedReason = "A rotation is already saved for this child."
                }
            default: items[index].isImported = received
            }
        }
        return DeviceCalendarReview(items: items, destination: destination)
    }

    /// Persist ownership first. A server commit followed by a lost reply is retried with the
    /// same record ID, expected revision and payload through put_record's operation receipt.
    func commit(_ reviewed: DeviceCalendarReview, selected: Set<String>,
                current: () throws -> DeviceCalendarReview?,
                write: (DeviceCalendarItem) async throws -> Void) async throws {
        guard !active else { throw WeekError("An import is already in progress.") }
        active = true
        defer { active = false }
        let changed = WeekError("The calendar or its audience changed. Review the destination and selected items again.")
        guard !selected.isEmpty, let latest = try current(), latest.destination == reviewed.destination else { throw changed }
        let selectedItems = latest.items.filter { selected.contains($0.id) }
        let previouslyImported = Set(latest.items.filter(\.isImported).map(\.id))
        guard selectedItems.count == selected.count, selectedItems.allSatisfy({ item in
            item.isImported || (item.unsupportedReason == nil && item.requiredChildIDs.isSubset(of: selected.union(previouslyImported))
                && reviewed.items.first { $0.id == item.id }?.content == item.content)
        }) else { throw changed }
        var receipt = try ledger()
        guard receipt.owner == nil || receipt.owner == reviewed.destination.owner else { throw changed }
        receipt.owner = reviewed.destination.owner
        receipt.deferred.insert(reviewed.destination.owner)
        try persist(receipt)
        // Children must exist before any event or private rotation that refers to them.
        let ordered = selectedItems.filter { $0.kind == .child } + selectedItems.filter { $0.kind != .child }
        for item in ordered where !item.isImported {
            try Task.checkCancellation()
            guard let now = try current(), now.destination == reviewed.destination,
                  let row = now.items.first(where: { $0.id == item.id }), row.unsupportedReason == nil,
                  row.content == item.content else { throw changed }
            try await write(row)
            // Mark the original owner's receipt even if the UI left while awaiting a committed write.
            receipt.imported.insert(item.id)
            try persist(receipt)
        }
    }
}

extension DeviceCalendarTransfer {
    fileprivate func source(store: AppStore) throws -> DeviceCalendarSource {
        guard let storage else { throw WeekError("Unlock this iPhone to check its saved calendar.") }
        #if DEBUG && targetEnvironment(simulator)
        if store.deviceCalendarTestFixture, try storage.load("local", as: [FamilyRecord].self) == nil {
            var child = FamilyRecord(kind: "child", payload: ["name":"Riley Morgan", "firstName":"Riley", "lastName":"Morgan"])
            child.author = DeviceCalendarSource.author
            var event = FamilyRecord(kind: "event", payload: ["title":"School concert", "date":"2026-11-26", "child":child.id])
            event.author = DeviceCalendarSource.author
            let additional = ["Library visit", "Winter rehearsal", "School closure", "Picture day"].map { title in
                var saved = FamilyRecord(kind: "event", payload: ["title": title, "date": "2026-12-01", "child": child.id])
                saved.author = DeviceCalendarSource.author
                return saved
            }
            try storage.save([child, event] + additional, for: "local")
        }
        #endif
        let scope = DeviceCalendarSource.scope
        let contact = try store.coParentInviteBook.savedContact(in: .init(account: nil, family: nil))
        return try DeviceCalendarSource(records: storage.load("local", as: [FamilyRecord].self) ?? [],
                    contact: contact, rotations: CalendarDraftVault.applied(for: scope),
                    unfinishedRotation: CalendarDraftVault.load(for: scope),
                    unfinishedSetupChildren: CalendarDraftVault.custodySetup(for: scope)?.children.map(\.firstName))
    }

    #if DEBUG && targetEnvironment(simulator)
    fileprivate func fixtureWrite(_ record: FamilyRecord, store: AppStore) throws {
        guard store.deviceCalendarTestFixture, let storage else { throw CancellationError() }
        let key = "test-import-" + store.calendarDraftScope
        var records = try storage.load(key, as: [FamilyRecord].self) ?? []
        if !records.contains(where: { $0.id == record.id }) {
            var saved = record
            saved.author = store.accountID
            saved.revision = 1
            records.append(saved)
            try storage.save(records, for: key)
        }
        store.records += records.filter { imported in !store.records.contains { $0.id == imported.id } }
    }
    #endif
}

extension AppStore {
    #if DEBUG && targetEnvironment(simulator)
    fileprivate var deviceCalendarTestFixture: Bool {
        guard backend == nil, DevelopmentFixture.manualSwap == nil, DevelopmentFixture.run != nil else { return false }
        let environment = ProcessInfo.processInfo.environment
        return ["returning", "new"].contains(environment["TW_TEST_AUTH"] ?? "") && environment["TW_TEST_DEVICE_IMPORT"] == "1"
    }
    #endif

    private var deviceCalendarDestination: DeviceCalendarDestination? {
        guard signedIn, role == "parent", familyResolution == .ready, pendingCode.isEmpty, let familyID else { return nil }
        let service: String
        if let backend, DevelopmentFixture.run == nil {
            service = backend.base.absoluteString
        } else {
            #if DEBUG && targetEnvironment(simulator)
            guard deviceCalendarTestFixture else { return nil }
            service = "test"
            #else
            return nil
            #endif
        }
        let parents = members.filter { $0.familyID == familyID && $0.role == "parent" }.sorted { $0.memberID < $1.memberID }
        guard let current = parents.first(where: { $0.id == accountID }),
              memberships.contains(where: { $0.familyID == familyID && $0.id == accountID && $0.memberID == current.memberID }) else { return nil }
        return DeviceCalendarDestination(service: service, account: accountID, family: familyID,
                                         generation: deviceCalendarSessionGeneration, parents: parents, accountEmail: backend?.accountEmail)
    }

    func deviceCalendarReview() throws -> DeviceCalendarReview? {
        guard let destination = deviceCalendarDestination else { return nil }
        let source = try deviceCalendarTransfer.source(store: self)
        let contact = try coParentInviteBook.savedContact(in: coParentInviteScope)
        return try deviceCalendarTransfer.review(source: source, destination: destination,
                  savedContact: contact,
                  applied: CalendarDraftVault.applied(for: calendarDraftScope))
    }

    func importDeviceCalendar(_ review: DeviceCalendarReview, selected: Set<String>) async throws {
        guard online, deviceCalendarDestination == review.destination else {
            throw WeekError("Connect to the family and review the destination before importing.")
        }
        if backend != nil {
            let parameters = ["p_family_id": review.destination.family]
            let data = try await rpc("family_members", parameters)
            let parents = try JSONDecoder.familyDecoder().decode([FamilyMember].self, from: data)
                .filter { $0.role == "parent" }.sorted { $0.memberID < $1.memberID }
            guard review.destination.hasAudience(parents) else {
                await refresh()
                throw WeekError("The family members changed. Review who can see this calendar again.")
            }
        }
        try await deviceCalendarTransfer.commit(review, selected: selected, current: {
            guard self.online else { throw WeekError("Reconnect to the family to finish importing.") }
            return try self.deviceCalendarReview()
        }, write: { item in
            switch item.content {
            case .record(let record):
                #if DEBUG && targetEnvironment(simulator)
                if self.deviceCalendarTestFixture { try self.deviceCalendarTransfer.fixtureWrite(record, store: self); return }
                #endif
                try await self.save(record)
            case .contact(let contact):
                let current = try self.coParentInviteBook.savedContact(in: self.coParentInviteScope)
                if current == nil {
                    try self.coParentInviteBook.save(CoParentInviteDraft(contact: contact), scope: self.coParentInviteScope)
                } else if current != contact {
                    throw WeekError("Review the contact already saved for this family.")
                }
            case .rotation(let draft):
                let applied = try CalendarDraftVault.applied(for: self.calendarDraftScope)
                if applied[draft.childID] == nil {
                    try CalendarDraftVault.updateApplied(draft, for: self.calendarDraftScope)
                } else if applied[draft.childID] != draft {
                    throw WeekError("Review the rotation already saved for this child.")
                }
            case .unsupported: throw WeekError("This item can only be kept on the iPhone.")
            }
        })
    }
}
