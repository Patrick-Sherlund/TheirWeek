import Foundation

enum CustodySetupMode: String, Codable {
    case same, separate
}

struct CustodySetupChild: Codable, Identifiable, Equatable {
    let id: String
    let firstName: String
    let fullName: String
    private let lastName: String?

    init(_ record: FamilyRecord) {
        id = record.id
        let full = record.payload["name"]?.trimmed ?? ""
        lastName = record.payload["lastName"]?.trimmed
        let legacyName = lastName == full ? nil : full
        firstName = PersonNameInput.givenName(firstName: record.payload["firstName"], legacyName: legacyName) ?? String(localized: "Child")
        fullName = full.isEmpty ? firstName : full
    }

    func pickerName(in roster: [Self]) -> String {
        let namesakes = roster.filter { $0.firstName.localizedCaseInsensitiveCompare(firstName) == .orderedSame }
        guard namesakes.count > 1 else { return firstName }
        if let initial = lastName?.first.map(String.init), !namesakes.contains(where: {
            $0.id != id && $0.lastName?.first.map(String.init)?.localizedCaseInsensitiveCompare(initial) == .orderedSame
        }) {
            return String(localized: "\(firstName) (\(initial).)")
        }
        guard let index = roster.firstIndex(where: { $0.id == id }) else { return firstName }
        return String(localized: "\(firstName) (Child \(index + 1))")
    }
}

extension FamilyRecord {
    func childPickerName(in roster: [FamilyRecord]) -> String {
        CustodySetupChild(self).pickerName(in: roster.map(CustodySetupChild.init))
    }
}

/// Keeps the shared rotation and the independently reviewed rotations until the parent saves.
struct CustodySetupDraft: Codable, Equatable {
    private let scope: String
    private(set) var children: [CustodySetupChild]
    private(set) var mode = CustodySetupMode.same
    private(set) var selectedChildID: String
    private(set) var sharedSchedule: ScheduleDraft
    private(set) var schedulesByChild: [String: ScheduleDraft] = [:]
    private(set) var reviewedIDs: Set<String> = []
    private var configuredIDs: Set<String> = []

    init(scope: String, children: [CustodySetupChild], sharedSchedule: ScheduleDraft,
         existingSchedules: [String: ScheduleDraft] = [:]) {
        self.scope = scope
        self.children = children
        self.sharedSchedule = sharedSchedule.settingsOnly
        selectedChildID = children.first?.id ?? ""
        for child in children {
            if let known = existingSchedules[child.id], known.isValidForSetup {
                if schedulesByChild.isEmpty { self.sharedSchedule = known.settingsOnly }
                schedulesByChild[child.id] = known.settingsOnly
                configuredIDs.insert(child.id)
            }
        }
        if children.count > 1, !configuredIDs.isEmpty {
            let selectedSeparate = existingSchedules.values.contains { $0.setupMode == .separate }
            let distinctRotations = schedulesByChild.values.contains { $0 != self.sharedSchedule }
            if selectedSeparate || distinctRotations {
                switchMode(.separate)
                reviewedIDs = configuredIDs
            }
        }
    }

    var activeSchedule: ScheduleDraft {
        if mode == .separate, let individual = schedulesByChild[selectedChildID] { return individual }
        return sharedSchedule
    }

    var isActiveValid: Bool { !children.isEmpty && activeSchedule.isValidForSetup }

    func childLabel(for id: String) -> String {
        children.first { $0.id == id }?.pickerName(in: children) ?? String(localized: "Child")
    }

    mutating func switchMode(_ requested: CustodySetupMode) {
        guard children.count >= 2, requested != mode else { return }
        if requested == .separate {
            for child in children where schedulesByChild[child.id] == nil {
                schedulesByChild[child.id] = sharedSchedule
            }
        }
        mode = requested
    }

    mutating func selectChild(_ id: String) {
        guard mode == .separate, children.contains(where: { $0.id == id }) else { return }
        selectedChildID = id
    }

    mutating func updateActive(_ schedule: ScheduleDraft) {
        let settings = schedule.settingsOnly
        guard settings != activeSchedule else { return }
        if mode == .same {
            sharedSchedule = settings
        } else {
            schedulesByChild[selectedChildID] = settings
            configuredIDs.insert(selectedChildID)
            reviewedIDs.remove(selectedChildID)
        }
    }

    var candidateChildIDsForCopy: [String] {
        guard mode == .separate else { return [] }
        return children.compactMap { child in
            guard child.id != selectedChildID, let source = schedulesByChild[child.id], source.isValidForSetup,
                  configuredIDs.contains(child.id) || reviewedIDs.contains(child.id) || source != activeSchedule else { return nil }
            return child.id
        }
    }

    mutating func copyFromSibling(_ source: String) {
        guard candidateChildIDsForCopy.contains(source), let schedule = schedulesByChild[source] else { return }
        schedulesByChild[selectedChildID] = schedule
        configuredIDs.insert(selectedChildID)
        reviewedIDs.remove(selectedChildID)
    }

    var nextChildID: String? {
        guard mode == .separate, let start = children.firstIndex(where: { $0.id == selectedChildID }) else { return nil }
        for offset in 1..<children.count {
            let next = children[(start + offset) % children.count].id
            if !reviewedIDs.contains(next) { return next }
        }
        return nil
    }

    mutating func reviewAndAdvance() {
        guard isActiveValid, let next = nextChildID else { return }
        reviewedIDs.insert(selectedChildID)
        selectedChildID = next
    }

    func schedulesForSaving() throws -> [ScheduleDraft] {
        guard isActiveValid, nextChildID == nil else {
            throw WeekError("Review each child’s schedule before saving.")
        }
        return try children.map { child in
            let candidate = mode == .same ? sharedSchedule : schedulesByChild[child.id]
            guard var schedule = candidate, schedule.isValidForSetup else {
                throw WeekError("Review the schedule for \(childLabel(for: child.id)).")
            }
            schedule.childID = child.id
            schedule.childName = child.fullName
            schedule.setupMode = mode
            return schedule
        }
    }

    /// Keep the original setup order and bind renamed, added or removed children by identity.
    mutating func reconcile(with profiles: [CustodySetupChild], familyZoneID: String? = nil) {
        let byID = Dictionary(uniqueKeysWithValues: profiles.map { ($0.id, $0) })
        let previous = Set(children.map(\.id))
        children = children.compactMap { byID[$0.id] } + profiles.filter { !previous.contains($0.id) }
        reviewedIDs.formIntersection(byID.keys)
        configuredIDs.formIntersection(byID.keys)
        schedulesByChild = schedulesByChild.filter { byID[$0.key] != nil }
        if byID[selectedChildID] == nil { selectedChildID = children.first?.id ?? "" }

        if let zone = familyZoneID {
            sharedSchedule.zoneID = zone
            for (id, schedule) in schedulesByChild where schedule.zoneID != zone {
                schedulesByChild[id]?.zoneID = zone
                reviewedIDs.remove(id)
            }
        }
        if mode == .separate {
            if children.count < 2 {
                if let remaining = schedulesByChild[selectedChildID] { sharedSchedule = remaining }
                mode = .same
            } else {
                for child in children where schedulesByChild[child.id] == nil {
                    schedulesByChild[child.id] = sharedSchedule
                }
            }
        }
    }

    @MainActor static func load(in store: AppStore, childIDs: Set<String>? = nil,
                                resumeSetup: Bool = true, counter: FamilyRecord? = nil) throws -> Self {
        guard store.role == "parent" else { throw WeekError("Only parents can set up a custody schedule.") }
        let scope = store.calendarDraftScope
        let children = store.children.filter { childIDs?.contains($0.id) ?? true }.map(CustodySetupChild.init)
        let zone = store.familyZone
        if let counter {
            guard let id = counter.payload["child"], children.count == 1, children.first?.id == id,
                  let cycle = CustodyCycle.decode(counter.payload) else {
                throw WeekError("This schedule request could not be opened.")
            }
            var schedule = ScheduleDraft(cycle: cycle, parentID: store.accountID, childID: id)
            if store.familyID != nil { schedule.zoneID = zone.identifier }
            return Self(scope: scope, children: children, sharedSchedule: schedule)
        }
        if resumeSetup, var restored = try CalendarDraftVault.custodySetup(for: scope) {
            guard restored.scope == scope else { throw WeekError("Open schedule setup again for this family.") }
            restored.reconcile(with: children, familyZoneID: store.familyID == nil ? nil : zone.identifier)
            return restored
        }

        let applied = try store.appliedCalendarSchedules()
        var fallback = applied[""] ?? ScheduleDraft(dateKey: FamilyDay(zone: zone).key(.now), zoneID: zone.identifier)
        let connectedZoneID = store.familyID == nil ? nil : zone.identifier
        if let connectedZoneID { fallback.zoneID = connectedZoneID }
        let known = existingSchedules(for: children, applied: applied, records: store.records,
                                      parentID: store.accountID, familyZoneID: connectedZoneID)
        var draft = Self(scope: scope, children: children, sharedSchedule: fallback, existingSchedules: known)
        if var legacy = CalendarDraftVault.load(for: scope),
           legacy.childID.isEmpty || children.contains(where: { $0.id == legacy.childID }),
           resumeSetup || (legacy.childID.isEmpty ? known.isEmpty && applied[""] == nil : known[legacy.childID] == nil) {
            if store.familyID != nil { legacy.zoneID = zone.identifier }
            if children.count >= 2 && !legacy.childID.isEmpty {
                draft.switchMode(.separate)
                draft.selectChild(legacy.childID)
            }
            draft.updateActive(legacy)
        }
        return draft
    }

    static func existingSchedules(for children: [CustodySetupChild], applied: [String: ScheduleDraft],
                                  records: [FamilyRecord], parentID: String, familyZoneID: String?) -> [String: ScheduleDraft] {
        var result = applied
        // The approved rule is authoritative over a device preview. Later approved revisions supersede earlier ones.
        let cycles = records.filter { $0.kind == "proposal" && $0.payload["type"] == "cycle" }
        let approved = cycles.filter { $0.payload["status"] == "approved" }
            .sorted { (Int($0.payload["baseRevision"] ?? "") ?? 0) < (Int($1.payload["baseRevision"] ?? "") ?? 0) }
        // Reopen our outstanding correction in the editor while Calendar continues to display the agreement.
        let outgoing = cycles.filter { $0.payload["status"] == "pending" && ($0.payload["proposer"] ?? $0.author) == parentID }
        for record in approved + outgoing {
            if let id = record.payload["child"], let cycle = CustodyCycle.decode(record.payload) {
                var plan = ScheduleDraft(cycle: cycle, parentID: parentID, childID: id)
                plan.setupMode = record.payload["custodySetupMode"].flatMap(CustodySetupMode.init(rawValue:))
                    ?? applied[id]?.setupMode
                result[id] = plan
            }
        }
        var known: [String: ScheduleDraft] = [:]
        for child in children {
            if var schedule = result[child.id] ?? result[""] {
                if let familyZoneID { schedule.zoneID = familyZoneID }
                known[child.id] = schedule
            }
        }
        return known
    }

    @MainActor func persist(in store: AppStore) throws {
        guard store.role == "parent", scope == store.calendarDraftScope else {
            throw WeekError("The active family changed. Open schedule setup again.")
        }
        try CalendarDraftVault.saveCustodySetup(self, for: scope)
    }
}

extension ScheduleDraft {
    mutating func setFirstParent(isSelf: Bool) {
        if pattern == .custom {
            if let first = blocks.first, first.firstParent != isSelf {
                for index in blocks.indices { blocks[index].firstParent.toggle() }
            }
        } else if pattern == .twoTwoFiveFive, startsWithA != isSelf {
            alternateChoiceA.toggle()
        }
        startsWithA = isSelf
    }

    init(cycle: CustodyCycle, parentID: String, childID: String) {
        let rule = cycle.relative(to: parentID)
        self.init(pattern: rule.pattern, dateKey: rule.anchor, zoneID: rule.zoneID, startsWithA: rule.startsWithA,
                  alternateChoiceA: rule.alternateChoiceA, timed: rule.handoffMinute != nil,
                  handoffMinute: rule.handoffMinute ?? 17 * 60, blocks: rule.blocks, childID: childID,
                  startsAtFirstBlock: rule.pattern == .twoTwoThree ? rule.startsAtFirstBlock : true,
                  initialPickupMinute: rule.initialPickupMinute, initialPickupLocation: rule.initialPickupLocation,
                  handoffLocation: rule.handoffLocation, handlingParentID: rule.handlingParentID)
    }

    fileprivate var settingsOnly: Self {
        var settings = self
        settings.childID = ""
        settings.childName = nil
        settings.savedAt = nil
        settings.shareAttempt = nil
        settings.setupMode = nil
        return settings
    }

    var isValidForSetup: Bool {
        cycle(parent: "", coParent: "").isValid
    }
}

extension CalendarDraftVault {
    static func hasCustodySetup(for scope: String) -> Bool {
        FileManager.default.fileExists(atPath: url(for: scope, prefix: "family-setup-").path)
    }

    static func custodySetup(for scope: String) throws -> CustodySetupDraft? {
        guard hasCustodySetup(for: scope) else { return nil }
        let data = try Data(contentsOf: url(for: scope, prefix: "family-setup-"))
        return try JSONDecoder().decode(CustodySetupDraft.self, from: data)
    }

    static func saveCustodySetup(_ draft: CustodySetupDraft, for scope: String) throws {
        try write(draft, to: url(for: scope, prefix: "family-setup-"))
    }

    static func removeCustodySetup(for scope: String) {
        try? FileManager.default.removeItem(at: url(for: scope, prefix: "family-setup-"))
    }
}
