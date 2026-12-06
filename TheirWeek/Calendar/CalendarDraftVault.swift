import Foundation
import CryptoKit
import Observation

struct ScheduleDraft: Codable, Equatable {
    var pattern: CustodyPattern = .twoTwoThree {
        didSet {
            if pattern == .twoTwoThree && oldValue != pattern { startsAtFirstBlock = true }
        }
    }
    var dateKey: String
    var zoneID: String
    var startsWithA = true
    var alternateChoiceA = true
    var timed = false
    var handoffMinute = 17 * 60
    var blocks = [CustodyBlock(firstParent: true, days: 3), CustodyBlock(firstParent: false, days: 4)]
    var childID = ""
    var childName: String?
    var savedAt: Date?
    var shareAttempt: CustodyShareAttempt?
    var setupMode: CustodySetupMode?
    // A new rotation begins with two nights on its chosen date. Older drafts decode this marker as nil.
    var startsAtFirstBlock: Bool? = true
    var initialPickupMinute: Int?
    var initialPickupLocation: String?
    var handoffLocation: String?
    var handlingParentID: String?

    func cycle(parent: String, coParent: String) -> CustodyCycle {
        CustodyCycle(pattern: pattern, anchor: dateKey, zoneID: zoneID,
                    parentA: parent, parentB: coParent, startsWithA: startsWithA,
                    alternateChoiceA: alternateChoiceA, blocks: blocks, handoffMinute: timed ? handoffMinute : nil,
                    startsAtFirstBlock: pattern == .twoTwoThree ? startsAtFirstBlock : nil,
                    initialPickupMinute: initialPickupMinute, initialPickupLocation: initialPickupMinute == nil ? nil : initialPickupLocation,
                    handoffLocation: timed ? handoffLocation : nil, handlingParentID: handlingParentID == "co-parent" ? coParent : handlingParentID)
    }
}

struct CustodyShareAttempt: Codable, Equatable {
    let record: FamilyRecord
    let coParentID: String
    var failure: String?
}

enum CalendarDraftVault {
    static var folder: URL {
        URL.applicationSupportDirectory.appending(path: DevelopmentFixture.run.map { "TestCalendar-" + $0 } ?? "TheirWeekCalendarDrafts")
    }
    static func url(for scope: String, prefix: String = "") -> URL {
        let key = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appending(path: prefix + key)
    }
    static func load(for scope: String) -> ScheduleDraft? {
        guard let data = try? Data(contentsOf: url(for: scope)) else { return nil }
        return try? JSONDecoder().decode(ScheduleDraft.self, from: data)
    }
    static func save(_ draft: ScheduleDraft, for scope: String) throws {
        try write(draft, to: url(for: scope))
    }
    static func write<T: Encodable>(_ value: T, to destination: URL) throws {
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        var directory = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        try JSONEncoder().encode(value).write(to: destination, options: [.atomic, .completeFileProtection])
    }
    static func applied(for scope: String) throws -> [String:ScheduleDraft] {
        let file = url(for: scope, prefix: "applied-")
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        return try JSONDecoder().decode([String:ScheduleDraft].self, from: Data(contentsOf: file))
    }
    static func apply(_ schedule: ScheduleDraft, for scope: String) throws {
        try updateApplied(schedule, for: scope)
        remove(for: scope)
    }
    static func updateApplied(_ schedule: ScheduleDraft, for scope: String) throws {
        var schedules = try applied(for: scope)
        schedules[schedule.childID] = schedule
        try write(schedules, to: url(for: scope, prefix: "applied-"))
    }
    static func remove(for scope: String) { try? FileManager.default.removeItem(at: url(for: scope)) }
    static func eraseSession(for scope: String) {
        removeCustodySubmission(for: scope)
        removeCustodySetup(for: scope)
        remove(for: scope)
        try? FileManager.default.removeItem(at: url(for: scope, prefix: "applied-"))
        try? FileManager.default.removeItem(at: url(for: scope, prefix: "mirror-"))
    }
}

extension AppStore {
    var calendarDraftScope: String { accountID + "|" + (familyID ?? "personal") }
    var coParentID: String? { members.first { $0.role == "parent" && $0.id != accountID }?.id }
    func custodyName(_ id: String) -> String {
        caregiverDisplayName(for: id) ?? (id == "co-parent" ? "Co-parent" : "Parent")
    }
    func savedCustodySchedule(for childID: String) -> ScheduleDraft? {
        guard role == "parent", let schedules = try? appliedCalendarSchedules() else { return nil }
        return schedules[childID] ?? schedules[""]
    }
    func latestSavedCustodySchedule(in schedules: [String: ScheduleDraft]) -> ScheduleDraft? {
        guard role == "parent" else { return nil }
        // Siblings in the same Save share a timestamp. Reopening starts with the first child in setup order.
        let ordered = (children.map(\.id) + [""]).compactMap { schedules[$0] }
        return ordered.reduce(nil as ScheduleDraft?) { latest, next in
            guard let latest, (latest.savedAt ?? .distantPast) >= (next.savedAt ?? .distantPast) else { return next }
            return latest
        }
    }

    func hasApprovedCustody(for childID: String) -> Bool {
        records.contains { $0.kind == "proposal" && $0.payload["status"] == "approved" &&
            $0.payload["child"] == childID && $0.payload["type"] == "cycle" }
    }

    func custodyProposal(_ draft: ScheduleDraft, for childID: String, counter: FamilyRecord? = nil) throws -> FamilyRecord {
        guard signedIn, role == "parent", online, familyID != nil, let coParentID,
              children.contains(where: { $0.id == childID }) else {
            throw WeekError("Connect both parents and choose a child before sharing this schedule.")
        }
        if let counter { try requireIndividualScheduleRequest(counter) }
        guard counter != nil || !records.contains(where: {
            $0.kind == "proposal" && $0.payload["status"] == "pending" && $0.payload["type"] == "cycle" && $0.payload["child"] == childID
        }) else { throw WeekError("A schedule for this child is already awaiting approval.") }
        let cycle = draft.cycle(parent: accountID, coParent: coParentID)
        guard cycle.zoneID == familyZone.identifier else {
            throw WeekError("Review the schedule in the family’s time zone before sharing it.")
        }
        var proposal = counter ?? FamilyRecord(kind: "proposal", payload: [:])
        proposal.familyID = familyID ?? ""
        if counter == nil { proposal.author = accountID }
        proposal.payload = ["type": "cycle", "status": "pending", "proposer": accountID,
                            "baseRevision": counter?.payload["baseRevision"] ?? String(approvedRevision), "child": childID,
                            "cycle": try cycle.encoded(), "start": draft.dateKey, "title": draft.pattern.rawValue]
        proposal.payload["custodySetupMode"] = draft.setupMode?.rawValue ?? counter?.payload["custodySetupMode"]
        try ScheduleRequestScope.recordCaregiverNames(in: &proposal, store: self)
        return proposal
    }

    func preparingToShare(_ draft: ScheduleDraft, for childID: String) throws -> ScheduleDraft {
        let proposed = try custodyProposal(draft, for: childID)
        guard let coParentID else { throw WeekError("Connect a co-parent before sharing the schedule.") }
        var result = draft
        result.childID = childID
        result.childName = children.first { $0.id == childID }?.payload["name"]
        if let attempt = draft.shareAttempt, attempt.coParentID == coParentID,
           attempt.record.familyID == proposed.familyID, attempt.record.author == accountID,
           attempt.record.payload.filter({ !["cycle", "caregiverNames"].contains($0.key) }) ==
                proposed.payload.filter({ !["cycle", "caregiverNames"].contains($0.key) }),
           CustodyCycle.decode(attempt.record.payload) == CustodyCycle.decode(proposed.payload),
           !records.contains(where: { $0.id == attempt.record.id && ["declined","withdrawn"].contains($0.payload["status"]) }) {
            return result
        }
        result.shareAttempt = CustodyShareAttempt(record: proposed, coParentID: coParentID)
        return result
    }
    var approvedRevision: Int {
        records.filter { $0.kind == "proposal" && $0.payload["status"] == "approved" }.count
    }
}

@MainActor @Observable final class DeviceCustodySharing {
    static let shared = DeviceCustodySharing()
    private(set) var active = Set<String>()
    private(set) var revision = 0

    /// The protected plan contains the complete immutable proposal before the first network call.
    func send(_ plan: ScheduleDraft, store: AppStore) async {
        guard let attempt = plan.shareAttempt, active.insert(attempt.record.id).inserted else { return }
        let scope = store.calendarDraftScope
        defer { active.remove(attempt.record.id); revision += 1 }
        do {
            guard store.role == "parent", store.online, store.accountID == attempt.record.author,
                  store.familyID == attempt.record.familyID, store.coParentID == attempt.coParentID else {
                throw WeekError("Review the connected parents before sharing this schedule.")
            }
            if let receipt = store.records.first(where: { $0.id == attempt.record.id }) {
                guard ["approved","pending"].contains(receipt.payload["status"]) else {
                    throw WeekError("This request has ended. Edit the schedule to send a new request.")
                }
            } else {
                try await store.save(attempt.record)
            }
            if store.calendarDraftScope == scope, var saved = store.savedCustodySchedule(for: plan.childID),
               saved.shareAttempt?.record.id == attempt.record.id, saved.shareAttempt?.failure != nil {
                saved.shareAttempt?.failure = nil
                try CalendarDraftVault.updateApplied(saved, for: scope)
            }
        } catch {
            guard store.calendarDraftScope == scope, var saved = store.savedCustodySchedule(for: plan.childID),
                  saved.shareAttempt?.record.id == attempt.record.id else { return }
            saved.shareAttempt?.failure = error.localizedDescription
            try? CalendarDraftVault.updateApplied(saved, for: scope)
        }
    }
}

struct DayCustody {
    var holder: String?
    var incoming: String?
    var handoff: Date?
    var schedule: FamilyRecord?
    var initialPickup: Date?
    var pickupLocation: String?
    var timeZone: TimeZone?
    /// Calendar dates belong to the rotation's zone even when a pickup is agreed in another zone.
    var scheduleTimeZone: TimeZone?
    var agreedPickup: CustodyPickup?
    var pickupAgreement: FamilyRecord?
    var transferDirection: HandoffDirection = .pickup
    var transferActorID: String?

    var overnightOwner: String? { incoming ?? holder }

    var pickup: CustodyPickup? {
        if let agreedPickup { return agreedPickup }
        guard let time = initialPickup ?? handoff, let owner = overnightOwner else { return nil }
        let location = pickupLocation?.trimmingCharacters(in: .whitespacesAndNewlines)
        return CustodyPickup(time: time, parentID: transferActorID ?? owner, location: location?.isEmpty == false ? location : nil)
    }
}

struct CustodyPickup: Identifiable, Hashable {
    let time: Date
    let parentID: String
    let location: String?
    var id: Date { time }
}

struct DayPickupGroup: Hashable {
    let pickup: CustodyPickup
    let independentAgreementID: String?
    let hasRecordedDriver: Bool
    let direction: HandoffDirection

    init?(_ custody: DayCustody) {
        guard let pickup = custody.pickup else { return nil }
        self.pickup = pickup
        independentAgreementID = custody.pickupAgreement?.id
        hasRecordedDriver = custody.agreedPickup != nil || custody.transferActorID != nil
        direction = custody.agreedPickup == nil ? custody.transferDirection : .pickup
    }
}

struct CustodyStay {
    let parentID: String
    let start: Date
    /// The last overnight of the stay, or nil if there is no scheduled end.
    let end: Date?
    let handoffs: [CustodyStayPickup]
    var agreement: FamilyRecord?
    var pickups: [CustodyPickup] { handoffs.map(\.pickup) }
}

struct CustodyStayPickup: Identifiable {
    let pickup: CustodyPickup
    let childIDs: [String]
    let sourceZone: TimeZone
    var agreement: FamilyRecord?
    var direction: HandoffDirection = .pickup
    var hasRecordedTime = true
    var hasRecordedDriver = true
    struct ID: Hashable {
        let agreement: String?
        let pickup: CustodyPickup
    }
    var id: ID { ID(agreement: agreement?.id, pickup: pickup) }
}

struct FamilyCustodyStay {
    let stay: CustodyStay
    let days: FamilyDay
    let children: [CustodySetupChild]
    let pickups: [CustodyStayPickup]
    var dayHandoff: DayStayHandoff?
}

extension CustodyCycle {
    func custody(on date: Date) -> DayCustody {
        custody(on: date, previousOwner: holder(on: days.adding(-1, to: date)), record: nil)
    }

    fileprivate func custody(on date: Date, previousOwner: String?, record: FamilyRecord?, swapOwner: String? = nil) -> DayCustody {
        let scheduledOwner = holder(on: date)
        let owner = swapOwner ?? scheduledOwner
        let pickup = days.key(date) == anchor && owner == scheduledOwner ? initialPickupMinute.map { days.time(on: date, minute: $0) } : nil
        if let previousOwner, let owner, previousOwner != owner,
           let transfer = pickup ?? handoffMinute.map({ days.time(on: date, minute: $0) }) {
            return DayCustody(holder: previousOwner, incoming: owner, handoff: transfer, schedule: record,
                              initialPickup: pickup, pickupLocation: pickup == nil ? handoffLocation : initialPickupLocation,
                              timeZone: days.calendar.timeZone, transferDirection: handlingParentID == previousOwner ? .dropoff : .pickup,
                              transferActorID: handlingParentID)
        }
        return DayCustody(holder: owner, schedule: record, initialPickup: pickup,
                          pickupLocation: pickup == nil ? nil : initialPickupLocation, timeZone: days.calendar.timeZone, transferActorID: handlingParentID)
    }
}

/// A custody exchange established by the child's approved schedule.
struct DayStayHandoff: Hashable {
    let sourceID: String?
    let recipientID: String
    let collectorID: String
    let time: Date?
    let location: String?
    let zone: TimeZone
    var direction: HandoffDirection = .pickup
    var hasRecordedDriver = true
}

struct CustodyTimeline {
    private struct Rule {
        let record: FamilyRecord
        let start: String
        let end: String?
        let cycle: CustodyCycle?
        let replacement: String?

        func includes(_ key: String) -> Bool { start <= key && (end.map { key <= $0 } ?? true) }
        func owner(on date: Date) -> String? { cycle?.holder(on: date) ?? replacement }
    }
    private var rulesByChild = [String: [Rule]]()
    private var pickupsByChild = [String: [String: (pickup: CustodyPickup, agreement: FamilyRecord)]]()
    private let day: FamilyDay
    private let pendingRecords: [FamilyRecord]
    private let handoffEdits: HandoffEditIndex

    init(records: [FamilyRecord], zone: TimeZone) {
        day = FamilyDay(zone: zone)
        let approved = records.filter { $0.kind == "proposal" && $0.payload["status"] == "approved" }
            .sorted { (Int($0.payload["baseRevision"] ?? "") ?? 0) > (Int($1.payload["baseRevision"] ?? "") ?? 0) }
        pendingRecords = records.filter { $0.kind == "proposal" && $0.payload["status"] == "pending" }
        handoffEdits = HandoffEditIndex(approvedNewestFirst: approved)
        for record in approved {
            if ["handoff", "overnight"].contains(record.payload["type"]) {
                let nights = OvernightPlan(stored: record)?.overnightChanges ?? HandoffOvernightChange.stored(in: record) ?? []
                for change in nights {
                    rulesByChild[change.childID, default: []].append(
                        Rule(record: record, start: change.date, end: change.date, cycle: nil, replacement: change.proposed))
                }
                continue
            }
            guard let child = record.payload["child"], let start = record.payload["start"] else { continue }
            if record.payload["type"] == "pickup" {
                guard let date = day.date(start), let parent = record.payload["replacement"],
                      let minute = Int(record.payload["pickupMinute"] ?? ""), (0..<1440).contains(minute) else { continue }
                let location = record.payload["location"]?.trimmed
                let pickup = CustodyPickup(time: day.time(on: date, minute: minute), parentID: parent,
                                          location: location?.isEmpty == false ? location : nil)
                for id in ScheduleRequestScope.childIDs(in: record) where pickupsByChild[id]?[start] == nil {
                    pickupsByChild[id, default: [:]][start] = (pickup, record)
                }
                continue
            }
            if record.payload["type"] == "swap" {
                guard let changes = SwapNights(payload: record.payload),
                      let firstParent = record.payload["replacement"], let returnParent = record.payload["returnReplacement"] else { continue }
                let nights = changes.taking.map { Rule(record: record, start: $0, end: $0, cycle: nil, replacement: firstParent) }
                    + changes.giving.map { Rule(record: record, start: $0, end: $0, cycle: nil, replacement: returnParent) }
                for id in ScheduleRequestScope.childIDs(in: record) {
                    rulesByChild[id, default: []].append(contentsOf: nights)
                }
                continue
            }
            let end = record.payload["type"] == "exception" ? record.payload["end"] ?? start : nil
            rulesByChild[child, default: []].append(Rule(record: record, start: start, end: end,
                                                        cycle: CustodyCycle.decode(record.payload), replacement: record.payload["replacement"]))
        }
    }

    private func rule(on date: Date, child: String) -> Rule? {
        rule(on: day.key(date), child: child)
    }

    private func rule(on key: String, child: String, includingHandoffNights: Bool = true) -> Rule? {
        rulesByChild[child]?.first { $0.includes(key) && (includingHandoffNights || !["handoff", "overnight"].contains($0.record.payload["type"])) }
    }

    /// A month column identifies a civil date, even when one child has a rotation in another zone.
    func monthCustody(on key: String, child: String, device: CustodyCycle? = nil) -> DayCustody {
        let current = rule(on: key, child: child)
        let cycle = effectiveCycle(for: current, on: key, child: child, device: device)
        let civil = cycle?.days ?? underlyingCycle(on: key, child: child, device: device)?.days ?? day
        guard let date = civil.date(key) else { return DayCustody() }
        let previousKey = civil.key(civil.adding(-1, to: date))
        let prior = rule(on: previousKey, child: child)
        let priorCycle = prior == nil ? device : prior?.cycle
        let previousOwner = priorCycle.flatMap { cycle in
            cycle.days.date(previousKey).flatMap(cycle.holder)
        } ?? prior?.replacement
        var result = cycle?.custody(on: date, previousOwner: previousOwner, record: current?.record,
                                    swapOwner: current?.replacement)
            ?? DayCustody(holder: current?.replacement, schedule: current?.record)
        result.scheduleTimeZone = civil.calendar.timeZone
        if let override = pickupsByChild[child]?[key] {
            result.pickupAgreement = override.agreement
            result.agreedPickup = override.pickup
            // An independent collector or school errand doesn't change the hours in either parent's care.
            if let previousOwner, let owner = result.overnightOwner, previousOwner != owner,
               override.pickup.parentID == owner, cycle?.handlingParentID == nil {
                result.holder = previousOwner
                result.incoming = owner
                result.handoff = override.pickup.time
                result.timeZone = day.calendar.timeZone
            }
        }
        applyHandoffEdits(to: &result, key: key, child: child)
        return result
    }

    func custody(on date: Date, child: String, device: CustodyCycle? = nil) -> DayCustody {
        var custody = scheduledCustody(on: date, child: child, device: device)
        let civil = device?.days ?? day
        if let override = pickupsByChild[child]?[civil.key(date)] {
            custody.agreedPickup = override.pickup
            custody.pickupAgreement = override.agreement
            custody.timeZone = day.calendar.timeZone
            if custody.handoff != nil { custody.handoff = override.pickup.time }
        }
        applyHandoffEdits(to: &custody, key: civil.key(date), child: child)
        return custody
    }

    private func effectiveCycle(for rule: Rule?, on key: String, child: String, device: CustodyCycle?) -> CustodyCycle? {
        if let rule, ["swap", "handoff", "overnight"].contains(rule.record.payload["type"]), rule.replacement != nil {
            return underlyingCycle(on: key, child: child, device: device)
        }
        return rule == nil ? device : rule?.cycle
    }

    private func underlyingCycle(on key: String, child: String, device: CustodyCycle?) -> CustodyCycle? {
        rulesByChild[child]?.first { $0.cycle != nil && $0.includes(key) }?.cycle ?? device
    }

    private func scheduledCustody(on date: Date, child: String, device: CustodyCycle?) -> DayCustody {
        let key = day.key(date)
        let current = rule(on: key, child: child)
        let cycle = effectiveCycle(for: current, on: key, child: child, device: device)
        let swapOwner = current?.replacement
        guard let cycle else { return DayCustody(holder: current?.replacement, schedule: current?.record) }
        let yesterday = cycle.days.adding(-1, to: date)
        let prior = rule(on: yesterday, child: child)
        let previousOwner = prior == nil ? device?.holder(on: yesterday) : prior?.owner(on: yesterday)
        return cycle.custody(on: date, previousOwner: previousOwner, record: current?.record, swapOwner: swapOwner)
    }

    func dayHandoff(on date: Date, child: String, custody: DayCustody,
                    device: CustodyCycle?) -> DayStayHandoff? {
        let key = (device?.days ?? day).key(date)
        if let effective = childHandoffs(on: key, child: child, device: device).first(where: { !$0.isIndependent }),
           custody.pickupAgreement == nil || effective.acceptedEditID != nil || effective.hasRecordedDriver {
            let civil = FamilyDay(zone: effective.zone)
            return DayStayHandoff(sourceID: effective.sourceID, recipientID: effective.recipientID,
                                  collectorID: effective.current.actorID,
                                  time: effective.current.minute.flatMap { m in civil.date(key).map { civil.time(on: $0, minute: m) } },
                                  location: effective.current.location.isEmpty ? nil : effective.current.location,
                                  zone: effective.zone, direction: effective.drivingDirection,
                                  hasRecordedDriver: effective.hasRecordedDriver)
        }
        guard let agreement = custody.schedule, let recipient = custody.overnightOwner,
              custody.pickupAgreement == nil, let pickup = custody.pickup,
              custody.initialPickup != nil || custody.incoming == recipient else { return nil }
        let civil = device?.days ?? day
        let yesterday = civil.adding(-1, to: date)
        let prior = scheduledCustody(on: yesterday, child: child, device: device)
        if prior.schedule != nil, let source = prior.overnightOwner, source != recipient,
           let outgoing = stay(containing: yesterday, child: child, device: device),
           let departure = outgoing.handoffs.first(where: { $0.agreement?.id == agreement.id && $0.pickup == pickup }) {
            return DayStayHandoff(sourceID: source, recipientID: recipient, collectorID: departure.pickup.parentID,
                                  time: departure.pickup.time, location: departure.pickup.location, zone: departure.sourceZone,
                                  direction: departure.direction, hasRecordedDriver: departure.hasRecordedDriver)
        }
        return DayStayHandoff(sourceID: nil, recipientID: recipient, collectorID: pickup.parentID,
                              time: pickup.time, location: pickup.location, zone: custody.timeZone ?? civil.calendar.timeZone,
                              direction: custody.transferDirection, hasRecordedDriver: custody.transferActorID != nil)
    }

    func stay(containing date: Date, child: String, device: CustodyCycle? = nil) -> CustodyStay? {
        let civil = device?.days ?? day
        return stay(on: civil.key(date), child: child, device: device, civil: civil)
    }

    private func stay(on nightKey: String, child: String, device: CustodyCycle?, civil: FamilyDay) -> CustodyStay? {
        guard let night = civil.date(nightKey) else { return nil }
        let selected = monthCustody(on: nightKey, child: child, device: device)
        guard let owner = selected.overnightOwner else { return nil }
        let rules = rulesByChild[child] ?? []
        // Start dates and the days after exceptions are the only places that can change
        // which agreement is effective. Jump between them for constant assignments.
        var boundaries = Set(rules.compactMap { civil.date($0.start) })
        boundaries.formUnion(rules.compactMap { $0.cycle?.anchor }.compactMap(civil.date))
        for end in rules.compactMap(\.end).compactMap(civil.date) {
            boundaries.insert(civil.adding(1, to: end))
        }
        if let device, let anchor = civil.date(device.anchor) { boundaries.insert(anchor) }
        let ordered = boundaries.sorted()

        func firstDifferentNight(direction: Int) -> Date? {
            var cursor = night
            while true {
                let agreement = rule(on: civil.key(cursor), child: child)
                let cycle = agreement == nil ? device : agreement?.cycle
                let next: Date
                if let cycle, cycle.rotatesBetweenParents {
                    next = civil.adding(direction, to: cursor)
                } else if direction > 0 {
                    guard let boundary = ordered.first(where: { $0 > cursor }) else { return nil }
                    next = boundary
                } else {
                    guard let boundary = ordered.last(where: { $0 <= cursor }) else { return nil }
                    next = civil.adding(-1, to: boundary)
                }
                guard next != cursor else { return nil }
                if monthCustody(on: civil.key(next), child: child, device: device).overnightOwner != owner { return next }
                cursor = next
            }
        }

        guard let previous = firstDifferentNight(direction: -1) else { return nil }
        let start = civil.adding(1, to: previous)
        let departure = firstDifferentNight(direction: 1)
        let end = departure.map { civil.adding(-1, to: $0) }
        var pickupDates: Set<Date> = [start]
        if let departure { pickupDates.insert(departure) }
        // An explicitly timed first pickup on a revised agreement can also fall inside
        // an otherwise uninterrupted stay with the same parent.
        var cycles = rules.compactMap(\.cycle)
        if let device { cycles.append(device) }
        for cycle in cycles where cycle.initialPickupMinute != nil {
            if let anchor = civil.date(cycle.anchor), anchor >= start, end.map({ anchor <= $0 }) ?? true {
                pickupDates.insert(anchor)
            }
        }
        for key in pickupsByChild[child]?.keys.sorted() ?? [] {
            if let date = civil.date(key), date >= start, departure.map({ date <= $0 }) ?? true {
                pickupDates.insert(date)
            }
        }
        for key in handoffEdits.arrivalDates(for: child) {
            if let date = civil.date(key), date >= start, departure.map({ date <= $0 }) ?? true { pickupDates.insert(date) }
        }
        let handoffs = pickupDates.sorted().flatMap { date -> [CustodyStayPickup] in
            let key = civil.key(date)
            let explicitlyUntimed = baseTransfer(on: key, child: child, device: device).map { $0.current.minute == nil } == true
            if handoffEdits.affects(date: key, child: child) || explicitlyUntimed {
                return childHandoffs(on: key, child: child, device: device).compactMap { effective in
                    let clock = FamilyDay(zone: effective.zone)
                    guard let civilDate = clock.date(key) else { return nil }
                    let instant = effective.current.minute.map { clock.time(on: civilDate, minute: $0) }
                    let pickup = CustodyPickup(time: instant ?? civilDate, parentID: effective.current.actorID,
                                               location: effective.current.location.isEmpty ? nil : effective.current.location)
                    let original = effective.isIndependent
                        ? pickupsByChild[child]?[effective.anchor]?.agreement : rule(on: effective.anchor, child: child)?.record
                    let agreement = effective.references[child].flatMap {
                        handoffEdits.record(child: child, anchor: effective.anchor, reference: $0)
                    } ?? original
                    return CustodyStayPickup(pickup: pickup, childIDs: [child], sourceZone: effective.zone,
                                             agreement: agreement, direction: effective.drivingDirection, hasRecordedTime: instant != nil,
                                             hasRecordedDriver: effective.hasRecordedDriver)
                }
            }
            let assignment = monthCustody(on: key, child: child, device: device)
            guard let pickup = assignment.pickup else { return [] }
            let sourceZone = assignment.pickupAgreement == nil ? assignment.timeZone ?? civil.calendar.timeZone : day.calendar.timeZone
            return [CustodyStayPickup(pickup: pickup, childIDs: child.isEmpty ? [] : [child],
                                     sourceZone: sourceZone,
                                     agreement: assignment.pickupAgreement ?? assignment.schedule,
                                     direction: assignment.pickupAgreement == nil ? assignment.transferDirection : .pickup,
                                     hasRecordedDriver: assignment.pickupAgreement != nil || assignment.transferActorID != nil)]
        }.sorted { $0.pickup.time < $1.pickup.time }
        return CustodyStay(parentID: owner, start: start, end: end, handoffs: handoffs, agreement: selected.schedule)
    }


    private func applyHandoffEdits(to custody: inout DayCustody, key: String, child: String) {
        guard handoffEdits.affects(date: key, child: child) else { return }
        let appointments = childHandoffs(on: key, child: child)
        let transfer = appointments.first { !$0.isIndependent }
        let independent = appointments.first { $0.isIndependent }

        func pickup(_ handoff: ScheduledHandoff) -> CustodyPickup? {
            let civil = FamilyDay(zone: handoff.zone)
            guard let date = civil.date(key), let minute = handoff.current.minute else { return nil }
            return CustodyPickup(time: civil.time(on: date, minute: minute), parentID: handoff.current.actorID,
                                 location: handoff.current.location.isEmpty ? nil : handoff.current.location)
        }

        custody.agreedPickup = nil
        custody.pickupAgreement = nil
        custody.initialPickup = nil
        custody.handoff = nil
        if let transfer {
            custody.agreedPickup = pickup(transfer)
            custody.handoff = custody.agreedPickup?.time
            custody.pickupLocation = transfer.current.location
            custody.timeZone = transfer.zone
            custody.transferActorID = transfer.current.actorID
            custody.transferDirection = transfer.direction
        }
        if let independent, let ref = independent.references[child] {
            custody.agreedPickup = pickup(independent)
            custody.pickupAgreement = handoffEdits.record(child: child, anchor: independent.anchor, reference: ref)
                ?? pickupsByChild[child]?[independent.anchor]?.agreement
            custody.timeZone = independent.zone
        }
    }

    /// The overnight on a civil date is independent of the adult transporting the child.
    func agreedOwner(on key: String, child: String, includingHandoffNights: Bool = true) -> String? {
        guard let rule = rule(on: key, child: child, includingHandoffNights: includingHandoffNights) else { return nil }
        if let cycle = rule.cycle {
            return cycle.days.date(key).flatMap(cycle.holder)
        }
        return rule.replacement
    }

    private func baseTransfer(on key: String, child: String, device: CustodyCycle? = nil) -> ScheduledHandoff? {
        // A combined change moves the original transport boundary. Reconstruct that
        // physical occurrence before applying its accepted move, even when the move
        // has also changed (or removed) the original night's custody boundary.
        let currentRule = rule(on: key, child: child, includingHandoffNights: false)
        guard let cycle = effectiveCycle(for: currentRule, on: key, child: child, device: device),
              let date = cycle.days.date(key),
              let recipient = agreedOwner(on: key, child: child, includingHandoffNights: false) ?? device?.holder(on: date) else { return nil }
        let priorKey = cycle.days.key(cycle.days.adding(-1, to: date))
        let previous = agreedOwner(on: priorKey, child: child, includingHandoffNights: false) ?? device?.holder(on: cycle.days.adding(-1, to: date))
        let startsWithPickup = cycle.anchor == key && cycle.initialPickupMinute != nil && cycle.holder(on: date) == recipient
        let hasTransfer = previous != nil && previous != recipient
        guard startsWithPickup || (hasTransfer && (cycle.handoffMinute != nil || cycle.handlingParentID != nil)) else {
            return nil
        }
        let source = hasTransfer ? previous : nil
        let actor = cycle.handlingParentID ?? recipient
        let direction: HandoffDirection = actor == source ? .dropoff : .pickup
        let fields = HandoffValues(date: key, minute: startsWithPickup ? cycle.initialPickupMinute : cycle.handoffMinute,
                                   location: (startsWithPickup ? cycle.initialPickupLocation : cycle.handoffLocation) ?? "",
                                   actorID: actor)
        let record = currentRule?.record
        // Recurring agreements belong to individual children. Compatible
        // occurrences can be edited together without a common setup batch.
        var group = startsWithPickup ? "initial" : "transition"
        if let record, record.payload["type"] == "swap" { group += "|incoming:" + record.id }
        if let prior = rule(on: priorKey, child: child, includingHandoffNights: false)?.record, prior.payload["type"] == "swap" { group += "|outgoing:" + prior.id }
        return ScheduledHandoff(anchor: key, direction: direction, sourceID: source, recipientID: recipient,
                                zone: cycle.days.calendar.timeZone, isIndependent: false,
                                occurrenceGroup: group, hasRecordedDriver: cycle.handlingParentID != nil,
                                current: fields, childIDs: [child], references: record.map { [child: $0.id] } ?? [:])
    }

    private func baseIndependent(on key: String, child: String) -> ScheduledHandoff? {
        guard let (pickup, record) = pickupsByChild[child]?[key] else { return nil }
        let recordedMinute = record.payload["pickupMinute"].flatMap(Int.init)
        let values = HandoffValues(date: key, minute: recordedMinute,
                                   location: pickup.location ?? "", actorID: pickup.parentID)
        return ScheduledHandoff(anchor: key, direction: .pickup, sourceID: nil,
                                recipientID: agreedOwner(on: key, child: child, includingHandoffNights: false) ?? pickup.parentID,
                                zone: day.calendar.timeZone, isIndependent: true, occurrenceGroup: record.id,
                                current: values, childIDs: [child], references: [child: record.id])
    }

    func hasHandoffEdit(on key: String, child: String) -> Bool {
        handoffEdits.affects(date: key, child: child)
    }

    func handoffs(anchoredOn key: String, child: String, device: CustodyCycle? = nil) -> [ScheduledHandoff] {
        var occurrences = [baseTransfer(on: key, child: child, device: device), baseIndependent(on: key, child: child)].compactMap { $0 }
        let structural = rule(on: key, child: child, includingHandoffNights: false)?.record
        let revision = Int(structural?.payload["baseRevision"] ?? "") ?? 0
        var existing = Set(occurrences.compactMap { $0.references[child] })
        for extra in handoffEdits.additions(anchoredOn: key, child: child, structuralRevision: revision) where existing.insert(extra.reference).inserted {
            // An added transfer belongs to the recurring agreement that supplied its terms.
            guard rulesByChild[child]?.first(where: { $0.cycle != nil && $0.includes(key) })?.record.id == extra.reference,
                  let occurrence = extra.occurrence(child: child, agreementID: extra.reference) else { continue }
            occurrences.append(occurrence)
        }
        return occurrences.compactMap { handoffEdits.applied(to: $0, child: child, structuralRevision: revision) }
    }

    private func childHandoffs(on key: String, child: String, device: CustodyCycle? = nil) -> [ScheduledHandoff] {
        handoffEdits.anchors(arrivingOn: key, child: child).union([key]).flatMap { anchor in
            handoffs(anchoredOn: anchor, child: child, device: device).filter { $0.current.date == key }
        }
    }

    func custodyTransfer(on key: String, child: String, to recipient: String?, device: CustodyCycle?) -> ScheduledHandoff? {
        childHandoffs(on: key, child: child, device: device)
            .first { !$0.isIndependent && $0.recipientID == recipient }
    }

    func handoffs(on dateKey: String, childIDs: [String], deviceCycles: [String: CustodyCycle] = [:],
                  distinguishRecordedDrivers: Bool = false) -> [ScheduledHandoff] {
        // The existing editor groups compatible occurrences by their terms. Display reads
        // also distinguish a confirmed driver from a default offered by that editor.
        struct Row: Hashable {
            let occurrence: ScheduledHandoff.Group
            let driverRecorded: Bool?
        }
        var groups = [Row: ScheduledHandoff]()
        for child in childIDs {
            for handoff in childHandoffs(on: dateKey, child: child, device: deviceCycles[child]) {
                let group = Row(occurrence: handoff.group, driverRecorded: distinguishRecordedDrivers ? handoff.hasRecordedDriver : nil)
                if var existing = groups[group] {
                    guard existing.references[child] == nil else { continue }
                    existing.childIDs.append(child)
                    existing.references[child] = handoff.references[child]
                    existing.acceptedEdits[child] = handoff.acceptedEdits[child]
                    groups[group] = existing
                } else { groups[group] = handoff }
            }
        }
        let order = Dictionary(childIDs.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        return groups.values.sorted {
            if $0.chronologicalOrder != $1.chronologicalOrder { return $0.chronologicalOrder < $1.chronologicalOrder }
            return (order[$0.childIDs.first ?? ""] ?? 0, $0.id) < (order[$1.childIDs.first ?? ""] ?? 0, $1.id)
        }
    }

    /// Enumerate the rotation dates that overlap this family day, including clock changes.
    func handoffs(onFamilyDay date: Date, childIDs: [String], deviceCycles: [String: CustodyCycle]) -> [ScheduledHandoff] {
        guard let interval = day.calendar.dateInterval(of: .day, for: date) else { return [] }
        let start = interval.start
        let end = interval.end
        let familyKey = day.key(start)
        var keys: Set<String> = [familyKey]
        let zones = childIDs.flatMap { rulesByChild[$0] ?? [] }.compactMap { $0.cycle?.days.calendar.timeZone }
            + deviceCycles.values.map { $0.days.calendar.timeZone }
        for zone in Set(zones) {
            let local = FamilyDay(zone: zone)
            var cursor = local.calendar.startOfDay(for: start)
            while cursor < end {
                keys.insert(local.key(cursor))
                guard let next = local.calendar.dateInterval(of: .day, for: cursor)?.end, next > cursor else { break }
                cursor = next
            }
        }
        return keys.flatMap { handoffs(on: $0, childIDs: childIDs, deviceCycles: deviceCycles) }
            .filter { handoff in
                if let instant = handoff.scheduledInstant { return start <= instant && instant < end }
                return handoff.current.date == familyKey
            }
            .sorted { $0.chronologicalOrder < $1.chronologicalOrder }
    }

    /// Search the agreed occurrences for the filtered children, then include
    /// compatible siblings in the result so the editor can widen the selection.
    func nextHandoffs(after dateKey: String?, childIDs: [String], including scope: Set<String>,
                      now: Date, deviceCycles: [String: CustodyCycle] = [:],
                      distinguishRecordedDrivers: Bool = false,
                      matching: (ScheduledHandoff) -> Bool = { _ in true }) -> [ScheduledHandoff] {
        let selected = childIDs.filter(scope.contains)
        guard !selected.isEmpty else { return [] }
        let rules = selected.flatMap { rulesByChild[$0] ?? [] }
        let localCycles = selected.compactMap { deviceCycles[$0] }
        let zones = Set(rules.compactMap { $0.cycle?.days.calendar.timeZone })
            .union(localCycles.map { $0.days.calendar.timeZone }).union([day.calendar.timeZone])
        let calendars = zones.map(FamilyDay.init(zone:))
        let localToday = calendars.map { $0.key(now) }.min() ?? day.key(now)
        let start: String
        if let dateKey {
            guard let viewed = day.date(dateKey) else { return [] }
            start = max(day.key(day.adding(1, to: viewed)), localToday)
        } else {
            start = localToday
        }

        // Between changes to the agreed rules the same rotation repeats.
        // Check one cycle and its boundary, then jump to the next dated change.
        var boundaries: Set<String> = [start]
        func breakAt(_ key: String) {
            if key >= start { boundaries.insert(key) }
        }
        for cycle in localCycles { breakAt(cycle.anchor) }
        for rule in rules {
            breakAt(rule.start)
            if let end = rule.end.flatMap(day.date) { breakAt(day.key(day.adding(1, to: end))) }
            if let anchor = rule.cycle?.anchor { breakAt(anchor) }
        }
        for child in selected {
            for key in pickupsByChild[child]?.keys.map({ $0 }) ?? [] { breakAt(key) }
            for key in handoffEdits.arrivalDates(for: child) { breakAt(key) }
            for key in handoffEdits.anchorDates(for: child) {
                if let moved = day.date(key) { breakAt(day.key(day.adding(1, to: moved))) }
            }
        }
        let ordered = boundaries.sorted()
        for (index, boundary) in ordered.enumerated() {
            guard let first = day.date(boundary) else { continue }
            let nextBoundary = index + 1 < ordered.count ? ordered[index + 1] : nil
            let period = selected.compactMap { child -> Int? in
                guard let cycle = effectiveCycle(for: rule(on: boundary, child: child), on: boundary,
                                                 child: child, device: deviceCycles[child]), cycle.rotatesBetweenParents,
                      cycle.handoffMinute != nil || cycle.handlingParentID != nil else { return nil }
                return cycle.cycleLength
            }.max() ?? 0
            for offset in 0...period {
                let key = day.key(day.adding(offset, to: first))
                if let nextBoundary, key >= nextBoundary { break }
                guard let earliest = handoffs(on: key, childIDs: selected, deviceCycles: deviceCycles)
                    .first(where: { $0.isUpcoming(at: now) && matching($0) }) else { continue }
                // At one instant siblings in different schedule zones can be
                // on different dates. Include the overlapping dates before
                // choosing the next instant and all groups tied at that time.
                let last = calendars.map { $0.key(earliest.chronologicalOrder.instant) }.max() ?? key
                var date = day.adding(offset, to: first)
                let lastDate = day.date(last) ?? date
                var candidates = [ScheduledHandoff]()
                while date <= lastDate {
                    candidates += handoffs(on: day.key(date), childIDs: childIDs, deviceCycles: deviceCycles,
                                           distinguishRecordedDrivers: distinguishRecordedDrivers).filter {
                        !scope.isDisjoint(with: $0.childIDs) && $0.isUpcoming(at: now) && matching($0)
                    }
                    let next = day.adding(1, to: date)
                    guard next > date else { break }
                    date = next
                }
                guard let slot = candidates.map(\.chronologicalOrder).min(by: <) else { return [] }
                return candidates.filter { $0.chronologicalOrder == slot }
            }
        }
        return []
    }

    func handoffs(for stay: FamilyCustodyStay, childIDs: [String]) -> [ScheduledHandoff] {
        let first = stay.days.key(stay.stay.start)
        let last = stay.stay.end.map { stay.days.key(stay.days.adding(1, to: $0)) }
        var keys: Set<String> = [first]
        if let last { keys.insert(last) }
        // A dated pickup can fall inside a stay, and an approved edit can move it.
        for child in childIDs {
            keys.formUnion(handoffEdits.arrivalDates(for: child))
            keys.formUnion(pickupsByChild[child]?.keys.map { $0 } ?? [])
            keys.formUnion((rulesByChild[child] ?? []).compactMap { $0.cycle?.initialPickupMinute == nil ? nil : $0.start })
        }
        return keys.sorted().flatMap { key in
            handoffs(on: key, childIDs: childIDs).filter { occurrence in
                let actual = occurrence.current.date
                let origin = occurrence.anchor
                return (actual >= first && (last.map { actual <= $0 } ?? true))
                    || (!occurrence.isIndependent && origin >= first && (last.map { origin <= $0 } ?? true))
            }
        }.sorted { $0.chronologicalOrder < $1.chronologicalOrder }
    }

    func issue(for occurrence: ScheduledHandoff, proposed: HandoffValues, children: [String],
               excluding: String? = nil) -> HandoffIssue? {
        do {
            let changes = try handoffOvernightChanges(for: occurrence, proposed: proposed, children: children, excluding: excluding)
            guard let first = changes.first else { return nil }
            let affected = changes.filter { $0.date == first.date && $0.current == first.current && $0.proposed == first.proposed }
            return .overnight(date: first.date, children: affected.map(\.childID), agreed: first.current, wouldBe: first.proposed)
        } catch {
            return .unavailable(error.localizedDescription)
        }
    }

    func handoffOvernightChanges(for occurrence: ScheduledHandoff, proposed: HandoffValues, children: [String],
                                 excluding: String? = nil) throws -> [HandoffOvernightChange] {
        let civil = FamilyDay(zone: occurrence.zone)
        guard !children.isEmpty, Set(children).count == children.count, Set(children).isSubset(of: Set(occurrence.childIDs)),
              proposed.date.utf8.count == 10, civil.date(proposed.date) != nil, proposed.minute.map({ (0..<1440).contains($0) }) ?? true,
              !proposed.actorID.isEmpty else { throw WeekError("Review the children and proposed handoff.") }

        if proposed.date != occurrence.current.date || proposed.minute != occurrence.current.minute,
           let date = civil.date(proposed.date), let minute = proposed.minute {
            let instant = civil.time(on: date, minute: minute)
            let clock = civil.calendar.dateComponents([.hour, .minute], from: instant)
            if civil.key(instant) != proposed.date || clock.hour != minute / 60 || clock.minute != minute % 60 {
                throw WeekError("This time does not occur on the proposed date. Choose another time.")
            }
        }
        let live = handoffs(on: occurrence.current.date, childIDs: children)
        guard live.contains(where: { row in
            row.group == occurrence.group && children.allSatisfy {
                row.references[$0] == occurrence.references[$0] && row.acceptedEdits[$0] == occurrence.acceptedEdits[$0]
            }
        }) else {
            throw WeekError(changedHandoffMessage(anchor: occurrence.anchor, references: occurrence.references,
                                                      children: children, original: occurrence.current, direction: occurrence.direction))
        }

        let changes = try movementEffects(for: occurrence, proposed: proposed, children: children, civil: civil)
        let fields = try occurrence.proposalFields(proposed: proposed, children: children, overnightChanges: changes)
        var candidate = FamilyRecord(kind: "proposal", payload: fields)
        if let excluding { candidate.id = excluding }
        if let conflict = ScheduleRequestScope.firstOverlap(for: candidate, records: pendingRecords, day: day) {
            throw WeekError("A pending schedule request already includes " + conflict.date + ".")
        }
        return changes
    }

    private func movementEffects(for occurrence: ScheduledHandoff, proposed: HandoffValues, children: [String],
                                 civil: FamilyDay) throws -> [HandoffOvernightChange] {
        // Overnight ownership is the assignment at the end of the civil day. Delaying
        // this transfer keeps its source caring for the crossed nights; advancing it
        // brings its recipient's stay forward. The driver plays no part in either case.
        let original = occurrence.current
        let changedSlot = original.date != proposed.date || original.minute != proposed.minute
        let lower = min(original.date, proposed.date), upper = max(original.date, proposed.date)
        guard var cursor = civil.date(lower) else { throw WeekError("Review the agreed handoff date.") }
        let delayed = proposed.date > original.date
        let preceding = civil.date(occurrence.anchor).map { civil.key(civil.adding(-1, to: $0)) }
        var changes: [HandoffOvernightChange] = []
        // Stop traversing distant years once even the raw terms could no longer fit.
        var minimumPayloadBytes = 0
        for child in children {
            let simultaneous = childHandoffs(on: proposed.date, child: child).contains { other in
                !isSameOccurrence(other, occurrence, child: child) && proposed.minute != nil
                    && other.current.minute == proposed.minute && other.current.actorID != proposed.actorID
            }
            if simultaneous { throw WeekError("Another handoff is scheduled on " + proposed.date + " at this time.") }
        }
        guard !occurrence.isIndependent, changedSlot else { return [] }
        let oldSlot = (original.date, original.minute ?? 0), newSlot = (proposed.date, proposed.minute ?? 0)
        let lowerMinute = (oldSlot < newSlot ? original : proposed).minute
        let upperMinute = (oldSlot < newSlot ? proposed : original).minute
        while civil.key(cursor) <= upper {
            let key = civil.key(cursor)
            for child in children {
                let others = childHandoffs(on: key, child: child).filter {
                    !$0.isIndependent && !isSameOccurrence($0, occurrence, child: child)
                }
                func conflict(with other: ScheduledHandoff) -> WeekError {
                    let action = other.direction == .pickup ? "pickup" : "drop-off"
                    let time = other.current.minute.map { civil.clock(civil.time(on: cursor, minute: $0)) }
                    let when = civil.shortDate(cursor) + (time.map { " at " + $0 } ?? "")
                    return WeekError("This move conflicts with the agreed " + action + " on " + when + ".")
                }
                for other in others {
                    if let minute = other.current.minute {
                        if key == lower, let earlier = lowerMinute, minute < earlier { continue }
                        if key == upper, let later = upperMinute, minute > later { continue }
                    }
                    throw conflict(with: other)
                }
                if key == proposed.date, let minute = proposed.minute {
                    let ordered = others.sorted { $0.chronologicalOrder < $1.chronologicalOrder }
                    if let source = occurrence.sourceID,
                       let preceding = ordered.last(where: { ($0.current.minute ?? 1440) < minute }),
                       preceding.recipientID != source { throw conflict(with: preceding) }
                    if let following = ordered.first(where: { ($0.current.minute ?? -1) > minute }),
                       let source = following.sourceID, source != occurrence.recipientID { throw conflict(with: following) }
                }
                guard original.date != proposed.date else { continue }
                guard let owner = agreedOwner(on: key, child: child) else {
                    throw WeekError("There is no agreed overnight on " + key + ". Review the schedule.")
                }
                if key == upper {
                    // The agreed destination still needs an overnight stay after a delayed move.
                    if delayed && owner != occurrence.recipientID {
                        if let other = others.first(where: { $0.recipientID == owner }) { throw conflict(with: other) }
                        throw WeekError("The agreed overnight on " + key + " is incompatible with this handoff.")
                    }
                    continue
                }
                guard let retained = delayed ? (occurrence.sourceID ?? preceding.flatMap { agreedOwner(on: $0, child: child) }) : occurrence.recipientID else {
                    throw WeekError("The agreed schedule does not identify who would have the children on " + key + ".")
                }
                if owner != retained {
                    minimumPayloadBytes += child.utf8.count + key.utf8.count + owner.utf8.count + retained.utf8.count
                    guard minimumPayloadBytes <= 65_536 else {
                        throw WeekError("This move is too large for one schedule request. Choose a closer handoff date.")
                    }
                    changes.append(.init(childID: child, date: key, current: owner, proposed: retained))
                }
            }
            if key == upper { break }
            let next = civil.adding(1, to: cursor)
            guard next > cursor else { throw WeekError("Review the proposed date.") }
            cursor = next
        }
        return changes
    }

    private func isSameOccurrence(_ first: ScheduledHandoff, _ second: ScheduledHandoff, child: String) -> Bool {
        first.anchor == second.anchor && first.references[child] == second.references[child]
    }

    private func changedHandoffMessage(anchor: String, references: [String: String], children: [String],
                                       original: HandoffValues, direction: HandoffDirection) -> String {
        let label = direction == .pickup ? "pickup" : "drop-off"
        var liveValues: [HandoffValues] = []
        for child in children {
            guard let reference = references[child],
                  let live = handoffs(anchoredOn: anchor, child: child).first(where: { $0.references[child] == reference })
            else { return "The agreed schedule no longer includes this " + label + " for the selected children. Reopen the day to review its handoffs." }
            liveValues.append(live.current)
        }
        var changedFields: [String] = []
        if liveValues.contains(where: { $0.date != original.date }) { changedFields.append("date") }
        if liveValues.contains(where: { $0.minute != original.minute }) { changedFields.append("time") }
        if liveValues.contains(where: { $0.location != original.location }) { changedFields.append("location") }
        if liveValues.contains(where: { $0.actorID != original.actorID }) { changedFields.append("handling adult") }
        if changedFields.isEmpty {
            return "The participants or agreed schedule for this " + label + " changed. Reopen the day to review its handoffs."
        }
        return "The agreed " + label + " has a different " + changedFields.formatted(.list(type: .and)) +
            ". Reopen it to review the current details."
    }

    func validateHandoffRequest(_ request: FamilyRecord) throws {
        guard let childData = request.payload["childIDs"],
              let children = try? JSONDecoder().decode([String].self, from: Data(childData.utf8)),
              children.first == request.payload["child"], children.count == Set(children).count,
              let original = HandoffValues(proposal: request, current: true),
              let proposal = HandoffValues(proposal: request), original != proposal,
              let refs = ScheduledHandoff.references(in: request), let anchor = request.payload["occurrenceDate"],
              let direction = request.payload["direction"].flatMap(HandoffDirection.init(rawValue:)),
              Set(refs.keys) == Set(children), !children.isEmpty else {
            throw WeekError("Review the selected children and proposed handoff changes.")
        }
        guard let occurrence = handoffs(on: original.date, childIDs: children).first(where: { $0.matches(request) }),
              occurrence.current == original, occurrence.direction.rawValue == request.payload["direction"],
              occurrence.sourceID == request.payload["source"], occurrence.recipientID == request.payload["destination"],
              occurrence.zone.identifier == request.payload["handoffZone"] else {
            throw WeekError(changedHandoffMessage(anchor: anchor, references: refs, children: children,
                                                  original: original, direction: direction))
        }
        let changes = try handoffOvernightChanges(for: occurrence, proposed: proposal, children: children, excluding: request.id)
        let stored = HandoffOvernightChange.stored(in: request) ?? []
        guard (request.payload["overnightChanges"] == nil) == changes.isEmpty,
              stored.count == changes.count, Set(stored) == Set(changes) else {
            throw WeekError("The affected nights have changed. Review the handoff and overnight assignments before sending.")
        }
    }

    private struct StayRange: Hashable {
        let parentID: String
        let firstNight: String
        let lastNight: String?
        let pickups: [CustodyPickup]
        let occurrenceGroups: [String?]
    }

    private struct ChildStay {
        let child: CustodySetupChild
        let stay: CustodyStay
        let days: FamilyDay
        let device: CustodyCycle?
        let range: StayRange
    }

    private struct DayStayGroup: Hashable {
        let range: StayRange
        let handoff: DayStayHandoff?
        let outgoingSwapID: String?
        let incomingSwapID: String?
    }

    private func childStays(on nightKey: String, children: [CustodySetupChild],
                            deviceCycle: (String) -> CustodyCycle?) -> [ChildStay] {
        children.compactMap { child in
            let device = deviceCycle(child.id)
            let civil = device?.days ?? day
            guard let night = civil.date(nightKey),
                  let stay = stay(containing: night, child: child.id, device: device) else { return nil }
            let provenance = stay.handoffs.map { handoff -> String? in
                guard let agreement = handoff.agreement else { return nil }
                if agreement.payload["type"] == "handoff", let anchor = agreement.payload["occurrenceDate"],
                   let reference = ScheduledHandoff.references(in: agreement)?[child.id] {
                    if pickupsByChild[child.id]?[anchor]?.agreement.id == reference { return reference }
                    return rule(on: anchor, child: child.id)?.record.payload["type"] == "swap" ? reference : nil
                }
                // Recurring agreements have a separate ID for each child. The
                // stay bounds and pickups identify compatible recurring stays.
                return agreement.payload["type"] == "cycle" ? nil : agreement.id
            }
            let range = StayRange(parentID: stay.parentID, firstNight: civil.key(stay.start),
                                  lastNight: stay.end.map(civil.key), pickups: stay.pickups, occurrenceGroups: provenance)
            return ChildStay(child: child, stay: stay, days: civil, device: device, range: range)
        }
    }

    /// A shared card represents the same civil nights and the same recorded handoffs.
    func familyStays(on nightKey: String, children: [CustodySetupChild],
                     deviceCycle: (String) -> CustodyCycle?) -> [FamilyCustodyStay] {
        var indexByGroup: [DayStayGroup: Int] = [:]
        var groups: [(members: [ChildStay], handoff: DayStayHandoff?)] = []
        for member in childStays(on: nightKey, children: children, deviceCycle: deviceCycle) {
            let child = member.child.id
            let device = member.device
            let handoff: DayStayHandoff?
            if member.range.firstNight == nightKey || handoffEdits.affects(date: nightKey, child: child) {
                guard let date = member.days.date(nightKey) else { continue }
                handoff = dayHandoff(on: date, child: child, custody: custody(on: date, child: child, device: device), device: device)
            } else {
                handoff = nil
            }
            let priorAgreement = handoff?.sourceID.flatMap { _ in
                rule(on: member.days.adding(-1, to: member.stay.start), child: child)?.record
            }
            let incomingAgreement = member.stay.agreement
            // Each approved swap names its own child group; recurring cycles are saved per child.
            let group = DayStayGroup(range: member.range, handoff: handoff,
                                     outgoingSwapID: priorAgreement?.payload["type"] == "swap" ? priorAgreement?.id : nil,
                                     incomingSwapID: handoff != nil && incomingAgreement?.payload["type"] == "swap" ? incomingAgreement?.id : nil)
            if let index = indexByGroup[group] {
                groups[index].members.append(member)
            } else {
                indexByGroup[group] = groups.count
                groups.append(([member], handoff))
            }
        }
        return groups.map { members, handoff in
            var summary = familySummary(for: members, representative: members[0])
            summary.dayHandoff = handoff
            return summary
        }
    }

    func familyStay(containing date: Date, childID: String, children: [CustodySetupChild],
                    deviceCycle: (String) -> CustodyCycle?) -> FamilyCustodyStay? {
        let selectedDevice = deviceCycle(childID)
        let selectedDays = selectedDevice?.days ?? day
        if children.isEmpty && childID.isEmpty {
            guard let selected = stay(containing: date, child: childID, device: selectedDevice) else { return nil }
            return FamilyCustodyStay(stay: selected, days: selectedDays, children: [], pickups: selected.handoffs)
        }
        let members = childStays(on: selectedDays.key(date), children: children) { id in
            id == childID ? selectedDevice : deviceCycle(id)
        }
        guard let selected = members.first(where: { $0.child.id == childID }) else { return nil }
        return familySummary(for: members.filter { $0.range == selected.range }, representative: selected)
    }

    private func familySummary(for members: [ChildStay], representative: ChildStay) -> FamilyCustodyStay {
        let children = members.map(\.child)
        let ids = children.map(\.id)
        let handoffs = representative.stay.handoffs.map {
            CustodyStayPickup(pickup: $0.pickup, childIDs: ids, sourceZone: $0.sourceZone, agreement: $0.agreement,
                              direction: $0.direction, hasRecordedTime: $0.hasRecordedTime, hasRecordedDriver: $0.hasRecordedDriver)
        }
        return FamilyCustodyStay(stay: representative.stay, days: representative.days,
                                children: children, pickups: handoffs)
    }
}

extension CustodyTimeline {
    /// Siblings share a preview when both sequences of overnight dates match. Their pickups can still differ.
    func stayPreviews(on nightKey: String, children: [CustodySetupChild],
                      deviceCycle: (String) -> CustodyCycle?) -> [FamilyStayPreview] {
        struct Span: Hashable {
            let owner: String
            let start: Date
            let end: Date?

            init(_ stay: CustodyStay) {
                owner = stay.parentID
                start = stay.start
                end = stay.end
            }
        }
        struct Pair: Hashable {
            let current: Span
            let following: Span?
        }
        var previews: [FamilyStayPreview] = []
        var indices: [Pair: Int] = [:]
        // The empty ID is the existing key for childless shared device schedules.
        let members: [CustodySetupChild?] = children.isEmpty ? [nil] : children.map(Optional.some)
        for child in members {
            let id = child?.id ?? ""
            let cycle = deviceCycle(id)
            guard let current = stay(on: nightKey, child: id, device: cycle, civil: day) else { continue }
            let following = followingStay(after: current, child: id, device: cycle)
            let transport = following.map {
                arrivalTransport(to: $0, from: current, child: id, device: cycle)
            }
            let pair = Pair(current: Span(current), following: following.map(Span.init))
            if let index = indices[pair], let child {
                previews[index].add(child: child, stay: current, transport: transport)
            } else {
                indices[pair] = previews.count
                let summary = FamilyCustodyStay(stay: current, days: day, children: child.map { [$0] } ?? [],
                                                pickups: current.handoffs)
                previews.append(FamilyStayPreview(current: summary, next: following, transportation: transport.map { [$0] } ?? []))
            }
        }
        return previews
    }

    private func followingStay(after current: CustodyStay, child: String, device: CustodyCycle?) -> CustodyStay? {
        guard let end = current.end else { return nil }
        let tomorrow = day.adding(1, to: end)
        if let adjacent = stay(on: day.key(tomorrow), child: child, device: device, civil: day) { return adjacent }

        // Across an unassigned gap, ownership can resume only at an agreement boundary or rotation anchor.
        // Jump to those actual dates, even when the next assignment is months or years away.
        var candidates: Set<String> = []
        let afterGap = day.key(tomorrow)
        func consider(_ key: String?) {
            if let key, key > afterGap { candidates.insert(key) }
        }
        consider(device?.anchor)
        for rule in rulesByChild[child] ?? [] {
            consider(rule.start)
            consider(rule.cycle?.anchor)
            if let last = rule.end.flatMap(day.date) { consider(day.key(day.adding(1, to: last))) }
        }
        for key in candidates.sorted() {
            if let next = stay(on: key, child: child, device: device, civil: day) { return next }
        }
        return nil
    }

    private func arrivalTransport(to following: CustodyStay, from current: CustodyStay,
                                  child: String, device: CustodyCycle?) -> StayTransportLine {
        let start = day.key(following.start)
        // A confirmed move can change the appointment date while keeping its original occurrence reference.
        let arriving = childHandoffs(on: start, child: child, device: device)
        let anchored = handoffs(anchoredOn: start, child: child, device: device)
        let relevant = (arriving + anchored).filter { handoff in
            guard handoff.recipientID == following.parentID else { return false }
            // A named pickup can be carried out by someone other than the parent receiving the child.
            if handoff.isIndependent { return handoff.current.date == start || handoff.anchor == start }
            return handoff.sourceID == nil || handoff.sourceID == current.parentID
        }
        // A school pickup can happen on the same date as the custody transfer, even
        // with the same collector. Prefer the actual transfer's confirmed terms.
        if let handoff = relevant.first(where: { !$0.isIndependent && $0.acceptedEditID != nil })
            ?? relevant.first(where: { !$0.isIndependent }) ?? relevant.first {
            return StayTransportLine(handoff: handoff)
        }
        return StayTransportLine(start: following.start, childID: child)
    }
}

private extension CustodyCycle {
    var rotatesBetweenParents: Bool {
        guard parentA != parentB else { return false }
        guard pattern == .custom else { return true }
        return blocks.contains(where: { $0.firstParent }) && blocks.contains(where: { !$0.firstParent })
    }
}

enum FamilyCalendarData {
    static func custody(on date: Date, child: String, records: [FamilyRecord], zone: TimeZone) -> DayCustody {
        CustodyTimeline(records: records, zone: zone).custody(on: date, child: child)
    }
}

extension CustodyTimeline {
    func hasAgreedSchedule(for child: String) -> Bool {
        rulesByChild[child]?.isEmpty == false
    }

    func overnightPlan(childIDs: [String], nights: Set<String>, caregiverID: String,
                       excluding requestID: String? = nil) throws -> OvernightPlan {
        guard !childIDs.isEmpty, Set(childIDs).count == childIDs.count, !caregiverID.isEmpty else {
            throw OvernightPlanIssue.unavailable("Choose children and a proposed caregiver.")
        }
        let dates = nights.sorted()
        guard !dates.isEmpty else { throw OvernightPlanIssue.unavailable("Choose at least one night.") }
        var changes = [HandoffOvernightChange]()
        var runs = [[String]]()
        for key in dates {
            guard let date = day.date(key), day.key(date) == key else { throw OvernightPlanIssue.unavailable("Choose a valid night.") }
            if let pending = ScheduleRequestScope.overnightReservation(on: key, children: Set(childIDs), in: pendingRecords,
                                                                     excluding: requestID, day: day) {
                throw OvernightPlanIssue.reservation(date: key, request: pending)
            }
            let prior = day.key(day.adding(-1, to: date))
            if !runs.isEmpty, runs[runs.count - 1].last == prior { runs[runs.count - 1].append(key) }
            else { runs.append([key]) }
            for child in childIDs {
                guard let owner = agreedOwner(on: key, child: child) else { throw OvernightPlanIssue.unassigned(child: child, date: key) }
                guard owner != caregiverID else { throw OvernightPlanIssue.alreadyStays(child: child, date: key, caregiver: caregiverID) }
                changes.append(.init(childID: child, date: key, current: owner, proposed: caregiverID))
            }
        }
        var transfers = [OvernightHandoffChange]()
        for run in runs {
            for child in childIDs {
                transfers += try overnightTransports(run: run, child: child, caregiver: caregiverID)
            }
        }
        let plan = OvernightPlan(childIDs: childIDs, dates: dates, caregiverID: caregiverID,
                                 overnightChanges: changes, handoffChanges: transfers)
        var candidate = FamilyRecord(kind: "proposal", payload: try plan.fields())
        if let requestID { candidate.id = requestID }
        if let conflict = ScheduleRequestScope.firstOverlap(for: candidate, records: pendingRecords, day: day) {
            throw OvernightPlanIssue.reservation(date: conflict.date, request: conflict.request)
        }
        return plan
    }

    /// Each run has two external boundaries. Work from the actual transport occurrences and
    /// keep an explicitly agreed time, driver and place when the same transfer moves.
    private func overnightTransports(run: [String], child: String, caregiver: String) throws -> [OvernightHandoffChange] {
        guard let first = run.first, let last = run.last, let end = day.date(last) else { return [] }
        let following = day.key(day.adding(1, to: end))
        var removed = [OvernightHandoffTerm]()
        var added = [OvernightHandoffTerm]()
        for key in run + [following] {
            guard let instant = day.date(key) else { continue }
            let prior = day.key(day.adding(-1, to: instant))
            let oldSource = agreedOwner(on: prior, child: child)
            let oldDestination = agreedOwner(on: key, child: child)
            let newSource = key == first ? oldSource : caregiver
            let newDestination = key == following ? oldDestination : caregiver
            guard (oldSource, oldDestination) != (newSource, newDestination) else { continue }

            if oldSource != oldDestination {
                let physical = childHandoffs(on: key, child: child)
                    .filter { !$0.isIndependent && $0.sourceID == oldSource && $0.recipientID == oldDestination }
                removed += physical.compactMap { OvernightHandoffTerm(occurrence: $0, child: child) }
            }
            guard let destination = newDestination, newSource != destination,
                  let rule = rulesByChild[child]?.first(where: { $0.cycle != nil && $0.includes(key) }),
                  let cycle = rule.cycle else { continue }
            let initial = newSource == nil && key == cycle.anchor && cycle.initialPickupMinute != nil
            guard newSource != nil || initial else { continue }
            let minute = initial ? cycle.initialPickupMinute : cycle.handoffMinute
            guard minute != nil || cycle.handlingParentID != nil else { continue }
            let actor = cycle.handlingParentID ?? destination
            let occurrence = ScheduledHandoff(anchor: key, direction: actor == newSource ? .dropoff : .pickup,
                sourceID: newSource, recipientID: destination, zone: cycle.days.calendar.timeZone, isIndependent: false,
                occurrenceGroup: "transition", current: .init(date: key, minute: minute,
                    location: (initial ? cycle.initialPickupLocation : cycle.handoffLocation) ?? "", actorID: actor),
                childIDs: [child], references: [child: rule.record.id])
            if let term = OvernightHandoffTerm(occurrence: occurrence, child: child) { added.append(term) }
        }
        var results = [OvernightHandoffChange]()
        for current in removed {
            if let index = added.firstIndex(where: { $0.source == current.source && $0.destination == current.destination }) {
                var moved = current
                moved.date = added.remove(at: index).date
                if moved != current { results.append(.init(childID: child, current: current, proposed: moved)) }
            } else if let index = added.firstIndex(where: { $0.anchor == current.anchor && $0.reference == current.reference && $0.date == current.date }) {
                // A first pickup can keep its occurrence and clock time but start the stay with a different parent.
                results.append(.init(childID: child, current: current, proposed: added.remove(at: index)))
            } else {
                results.append(.init(childID: child, current: current, proposed: nil))
            }
        }
        results += added.map { OvernightHandoffChange(childID: child, current: nil, proposed: $0) }
        for change in results {
            guard let proposed = change.proposed, let minute = proposed.minute else { continue }
            if childHandoffs(on: proposed.date, child: child).contains(where: { occurrence in
                occurrence.isIndependent && occurrence.current.minute == minute && occurrence.current.actorID != proposed.actor
            }) {
                throw OvernightPlanIssue.unavailable("An agreed pickup on " + proposed.date + " conflicts with the proposed handoff.")
            }
        }
        return results
    }

    func validateOvernightRequest(_ request: FamilyRecord, children: [FamilyRecord] = []) throws {
        guard let stored = OvernightPlan(stored: request) else { throw WeekError("Review the selected children and nights again.") }
        let names = ScheduleRequestScope.childNames(for: request, children: children)
        let childNames = Dictionary(zip(ScheduleRequestScope.childIDs(in: request), names), uniquingKeysWith: { first, _ in first })
        func scope(_ child: String) -> String { childNames[child] ?? "a selected child" }
        let actual: OvernightPlan
        do {
            actual = try overnightPlan(childIDs: stored.childIDs, nights: Set(stored.dates),
                                       caregiverID: stored.caregiverID, excluding: request.id)
        } catch OvernightPlanIssue.unassigned(let child, let date) {
            throw WeekError("There is no agreed overnight for " + scope(child) + " on " + date + ". Review this night.")
        } catch OvernightPlanIssue.alreadyStays(let child, let date, _) {
            throw WeekError("The agreed overnight for " + scope(child) + " on " + date + " changed. Review this night.")
        }
        let oldNights = Set(stored.overnightChanges), oldTransfers = Set(stored.handoffChanges)
        guard stored.overnightChanges.count == oldNights.count, stored.handoffChanges.count == oldTransfers.count else {
            throw WeekError("Review the requested nights and handoffs again.")
        }
        if let changed = Set(actual.overnightChanges).symmetricDifference(oldNights)
            .min(by: { ($0.date, $0.childID) < ($1.date, $1.childID) }) {
            throw WeekError("The agreed overnight for " + scope(changed.childID) + " on " + changed.date + " changed. Review this night.")
        }
        if let changed = Set(actual.handoffChanges).symmetricDifference(oldTransfers).map({ change in
            (date: change.current?.date ?? change.proposed?.date ?? "", child: change.childID)
        }).min(by: { ($0.date, $0.child) < ($1.date, $1.child) }) {
            throw WeekError("The agreed handoff for " + scope(changed.child) + " on " + changed.date + " changed. Review this handoff.")
        }
    }
}
