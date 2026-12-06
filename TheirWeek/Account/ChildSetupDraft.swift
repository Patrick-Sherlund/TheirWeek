import Foundation
import Observation

@MainActor
protocol ChildSetupStorage: AnyObject {
    var calendarDraftScope: String { get }
    var familyID: String? { get }
    var role: String { get }
    var children: [FamilyRecord] { get }
    func save(_ record: FamilyRecord) async throws
}

extension AppStore: ChildSetupStorage {}

@MainActor @Observable
final class ChildSetupDraft {
    @MainActor @Observable
    final class Entry: Identifiable {
        let id: String
        var name: PersonNameInput
        fileprivate(set) var isListed: Bool
        fileprivate var saved: FamilyRecord?
        fileprivate var attempted: FamilyRecord?
        fileprivate var importedFromID: String?

        fileprivate init(record: FamilyRecord? = nil, draftID: String? = nil) {
            id = record?.id ?? draftID ?? UUID().uuidString.lowercased()
            name = Self.name(from: record)
            isListed = record != nil
            saved = record
        }

        fileprivate static func name(from record: FamilyRecord?) -> PersonNameInput {
            let data = record?.payload ?? [:]
            let legacy = data["name"]?.trimmed == data["lastName"]?.trimmed ? nil : data["name"]
            let given = data["firstName"] ?? PersonNameInput.givenName(firstName: nil, legacyName: legacy)
            return PersonNameInput(firstName: given ?? "", lastName: data["lastName"] ?? "")
        }
        var displayName: String { name.displayName }

        var pickerChild: CustodySetupChild {
            var record = saved ?? FamilyRecord(kind: "child", payload: [:])
            record.id = id
            record.payload["firstName"] = name.firstName
            record.payload["lastName"] = name.lastName
            return CustodySetupChild(record)
        }
        var isPartial: Bool { !displayName.isEmpty && !complete }
        var complete: Bool { !name.firstName.trimmed.isEmpty && !name.lastName.trimmed.isEmpty }
        fileprivate var edited: Bool {
            let original = Self.name(from: saved)
            return name.firstName.trimmed != original.firstName.trimmed || name.lastName.trimmed != original.lastName.trimmed
        }
        // Older profiles may have a single display name. Keep it intact until the parent edits it.
        fileprivate var ready: Bool { complete || (saved != nil && !edited) }
    }

    private(set) var entries: [Entry]
    private(set) var expandedID: String?
    var error: String?
    private var scope: String?
    private var activeSave: UUID?
    private var submitted = false
    private var openingForAccount: String?
    private var submission: Submission?

    // A cold launch can follow a committed family creation but precede its response.
    // Keep only explicitly submitted children, including their original record IDs.
    private struct Submission: Codable {
        struct Child: Codable {
            let id: String
            let name: PersonNameInput
            let listed: Bool
        }
        let operationID: String
        let familyID: String?
        let children: [Child]

        @MainActor static func file(for store: AppStore) -> URL {
            let account = (store.backend?.base.host ?? "fixture") + "|" + store.accountID
            return CalendarDraftVault.url(for: account, prefix: "organizer-children-")
        }
    }

    init() {
        let first = Entry()
        entries = [first]
        expandedID = first.id
    }

    var saving: Bool { activeSave != nil }
    var hasUnsavedInput: Bool { entries.contains { $0.edited || $0.attempted != nil } }
    var listedEntries: [Entry] { entries.filter(\.isListed) }
    var newEntry: Entry? { entries.first { !$0.isListed } }
    var canAdd: Bool {
        !saving && !submitted && !entries.isEmpty && entries.allSatisfy(\.ready)
    }
    var canSave: Bool {
        !saving && !submitted && entries.contains { $0.ready } &&
            entries.allSatisfy { $0.ready || (!$0.isListed && $0.attempted == nil && $0.displayName.isEmpty) }
    }
    var canFinishEditing: Bool {
        !saving && !submitted && entries.contains { $0.id == expandedID && $0.isListed && $0.ready }
    }
    var canCancelSibling: Bool {
        guard !saving, !submitted, !listedEntries.isEmpty, let sibling = newEntry else { return false }
        return expandedID == sibling.id && sibling.attempted == nil && sibling.saved == nil
    }

    func prepare(in store: any ChildSetupStorage) {
        if let openingForAccount, (store as? AppStore)?.accountID == openingForAccount, saving { return }
        if scope != store.calendarDraftScope || submitted || (!saving && !hasUnsavedInput && expandedID == nil) {
            discard(in: store)
            guard let app = store as? AppStore, app.signedIn, app.pendingCode.isEmpty,
                  let data = try? Data(contentsOf: Submission.file(for: app)),
                  let pending = try? JSONDecoder().decode(Submission.self, from: data),
                  pending.familyID == nil || pending.familyID == app.familyID else { return }
            submission = pending
            for child in pending.children where !entries.contains(where: { $0.id == child.id }) {
                let entry = Entry(draftID: child.id)
                entry.name = child.name
                entry.isListed = child.listed
                entries.append(entry)
            }
            entries.removeAll { !$0.isListed && $0.displayName.isEmpty }
            expandedID = newEntry?.id
        }
    }

    func discardSubmission(in store: AppStore) {
        if submission != nil { try? FileManager.default.removeItem(at: Submission.file(for: store)) }
        discard(in: store)
    }

    func discard(in store: any ChildSetupStorage) {
        scope = store.calendarDraftScope
        activeSave = nil
        openingForAccount = nil
        submission = nil
        submitted = false
        error = nil
        entries = store.children.map { Entry(record: $0) }
        expandedID = nil
        if entries.isEmpty { appendBlank() }
    }

    func edit(_ id: String) {
        guard !saving, !submitted, entries.contains(where: { $0.id == id }) else { return }
        expandedID = id
        error = nil
    }

    func finishEditing() {
        guard canFinishEditing else { return }
        expandedID = newEntry?.id
        error = nil
    }

    func add() {
        guard canAdd else { return }
        error = nil
        newEntry?.isListed = true
        appendBlank()
    }

    private func appendBlank() {
        let blank = Entry()
        entries.append(blank)
        expandedID = blank.id
    }

    func canRemove(_ id: String) -> Bool {
        guard !saving, !submitted, id == expandedID, let entry = entries.first(where: { $0.id == id }) else { return false }
        // Onboarding removes draft entries. A confirmed or interrupted write belongs to the family.
        return entry.isListed && entry.saved == nil && entry.attempted == nil
    }

    func remove(_ id: String) {
        guard canRemove(id) else { return }
        entries.removeAll { $0.id == id }
        expandedID = newEntry?.id
        if entries.isEmpty { appendBlank() }
        error = nil
    }

    func cancelSibling() {
        guard canCancelSibling, let sibling = newEntry else { return }
        entries.removeAll { $0.id == sibling.id }
        expandedID = nil
        error = nil
    }

    func importProfile(_ record: FamilyRecord) {
        guard !saving, !submitted, record.kind == "child" else { return }
        let imported = Entry.name(from: record)
        if let matching = entries.first(where: { $0.id == record.id || $0.importedFromID == record.id }) {
            edit(matching.id)
            return
        }
        if let sibling = newEntry, sibling.ready {
            sibling.isListed = true
        }
        if let sibling = newEntry, sibling.isPartial || sibling.attempted != nil || sibling.importedFromID != nil {
            // The imported child can be reviewed without replacing a sibling's unfinished name.
            let profile = Entry()
            profile.name = imported
            profile.importedFromID = record.id
            profile.isListed = true
            entries.insert(profile, at: entries.count - 1)
            edit(profile.id)
        } else {
            if newEntry == nil { appendBlank() }
            newEntry?.name = imported
            newEntry?.importedFromID = record.id
            expandedID = newEntry?.id
            error = nil
        }
    }

    func save(in store: any ChildSetupStorage) async -> Bool {
        guard canSave, scope == store.calendarDraftScope else { return false }
        let app = store as? AppStore
        let organizer = app.flatMap { $0.signedIn && ($0.familyID == nil || submission != nil) ? $0 : nil }
        guard organizer != nil || store.role == "parent" else { return false }
        let token = UUID()
        activeSave = token
        error = nil
        defer {
            if activeSave == token { activeSave = nil; openingForAccount = nil }
        }
        do {
            let included = entries.filter { $0.saved != nil || !$0.displayName.isEmpty }
            try validate(included, otherChildren: store.children)
            if let organizer {
                let user = organizer.accountID
                let file = Submission.file(for: organizer)
                let originalIDs = Set(submission?.children.map(\.id) ?? [])
                let children = included.filter { $0.saved == nil || originalIDs.contains($0.id) }
                    .map { Submission.Child(id: $0.id, name: $0.name, listed: $0.isListed) }
                guard let operationID = submission?.operationID ?? children.first?.id else {
                    throw WeekError("Add a child before saving family setup.")
                }
                let staged = Submission(operationID: operationID, familyID: submission?.familyID, children: children)
                try CalendarDraftVault.write(staged, to: file)
                submission = staged
                openingForAccount = user
                let family = try await organizer.ensureOnboardingFamily(operationID: operationID)
                guard activeSave == token, organizer.accountID == user, organizer.familyID == family,
                      organizer.role == "parent", organizer.pendingCode.isEmpty,
                      staged.familyID == nil || staged.familyID == family else { throw CancellationError() }
                scope = store.calendarDraftScope
                let bound = Submission(operationID: operationID, familyID: family, children: children)
                try CalendarDraftVault.write(bound, to: file)
                submission = bound
                openingForAccount = nil
                try validate(included, otherChildren: store.children)
            }
            for entry in included {
                try checkScope(store, token: token)
                // Replay an interrupted operation before applying subsequent edits to its record.
                if let attempted = entry.attempted {
                    try await commit(attempted, for: entry, in: store, token: token)
                }
                if entry.edited {
                    var record = entry.saved ?? FamilyRecord(kind: "child", payload: [:])
                    record.id = entry.id
                    record.familyID = store.familyID ?? ""
                    record.payload["name"] = entry.displayName
                    record.payload["firstName"] = entry.name.firstName.trimmed
                    record.payload["lastName"] = entry.name.lastName.trimmed
                    try await commit(record, for: entry, in: store, token: token)
                }
            }
            if let organizer {
                try FileManager.default.removeItem(at: Submission.file(for: organizer))
                submission = nil
            }
            submitted = true
            return true
        } catch {
            guard activeSave == token else { return false }
            if let openingForAccount, organizer?.accountID == openingForAccount, scope != store.calendarDraftScope {
                self.openingForAccount = nil
                prepare(in: store)
            }
            if scope == store.calendarDraftScope { self.error = error.localizedDescription }
            return false
        }
    }

    private func validate(_ included: [Entry], otherChildren: [FamilyRecord]) throws {
        let ids = Set(included.map(\.id))
        let otherNames = otherChildren.filter { !ids.contains($0.id) }.compactMap { $0.payload["name"] }
        for entry in included where entry.edited {
            guard entry.complete, entry.name.isValid else {
                expandedID = entry.id
                throw WeekError("Use 100 characters or fewer for the full name.")
            }
            let otherEntries = included.filter { $0.id != entry.id }.map(\.displayName)
            guard !(otherEntries + otherNames).contains(where: {
                $0.localizedCaseInsensitiveCompare(entry.displayName) == .orderedSame
            }) else {
                expandedID = entry.id
                throw WeekError("A child with this name is already in the family.")
            }
        }
    }

    private func checkScope(_ store: any ChildSetupStorage, token: UUID) throws {
        guard activeSave == token, scope == store.calendarDraftScope, store.role == "parent" else {
            throw WeekError("The active family changed. Open family setup again.")
        }
    }

    private func commit(_ record: FamilyRecord, for entry: Entry, in store: any ChildSetupStorage, token: UUID) async throws {
        if let known = store.children.first(where: { $0.id == entry.id }) {
            if known.payload == record.payload {
                entry.saved = known
                entry.attempted = nil
                return
            }
            if known.revision != record.revision {
                entry.saved = known
                entry.attempted = nil
                throw changedProfile(known)
            }
        }
        entry.attempted = record
        do {
            try await store.save(record)
        } catch let rejection as BackendError where (400..<500).contains(rejection.status) && rejection.status != 408 {
            // A rejected request made no write. A corrected draft may submit a different payload.
            entry.attempted = nil
            throw rejection
        } catch where store.familyID == nil {
            // The local store publishes its snapshot only after a successful disk save.
            entry.attempted = nil
            throw error
        }
        try checkScope(store, token: token)
        guard let committed = store.children.first(where: { $0.id == entry.id }) else {
            throw WeekError("The saved profile is unavailable. Please try again.")
        }
        entry.saved = committed
        entry.attempted = nil
        guard committed.payload == record.payload else {
            throw changedProfile(committed)
        }
    }

    private func changedProfile(_ record: FamilyRecord) -> WeekError {
        WeekError("\(CustodySetupChild(record).firstName)’s profile changed. Review the name and try again.")
    }
}
