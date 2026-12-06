import Foundation

/// Each set is shared by all children in a proposal. A counter reorients the same nights to its author.
struct SwapNights: Equatable {
    var taking: Set<String>
    var giving: Set<String>

    init(taking: Set<String>, giving: Set<String>) {
        self.taking = taking
        self.giving = giving
    }

    init?(payload: [String: String], deduplicateForDisplay: Bool = false) {
        guard let legs = Self.recordedLegs(in: payload) else { return nil }
        self.init(taking: Set(legs.taking), giving: Set(legs.giving))
        guard taking.isDisjoint(with: giving) else { return nil }
        // Legacy records can repeat a key on its own leg. Read-only summaries may
        // count it once. Decisions still require an unambiguous, validated payload.
        if !deduplicateForDisplay, taking.count != legs.taking.count || giving.count != legs.giving.count { return nil }
    }

    fileprivate static func recordedLegs(in payload: [String: String]) -> (taking: [String], giving: [String])? {
        guard let first = payload["start"], let second = payload["returnNight"] else { return nil }
        if payload["firstNights"] == nil && payload["returnNights"] == nil {
            return ([first], [second])
        }
        func nights(_ field: String, startingWith anchor: String) -> [String]? {
            guard let text = payload[field],
                  let dates = try? JSONDecoder().decode([String].self, from: Data(text.utf8)),
                  dates.first == anchor else { return nil }
            return dates
        }
        guard let taking = nights("firstNights", startingWith: first),
              let giving = nights("returnNights", startingWith: second) else { return nil }
        return (taking, giving)
    }

    init?(payload: [String: String], takingParent: String, deduplicateForDisplay: Bool = false) {
        guard let nights = SwapNights(payload: payload, deduplicateForDisplay: deduplicateForDisplay) else { return nil }
        if payload["replacement"] == takingParent { self = nights }
        else if payload["returnReplacement"] == takingParent { self.init(taking: nights.giving, giving: nights.taking) }
        else { return nil }
    }

    func fields(takerID: String, otherID: String) throws -> [String: String] {
        let first = taking.sorted(), second = giving.sorted()
        guard let start = first.first, let returnNight = second.first, taking.isDisjoint(with: giving) else {
            throw WeekError("Choose different nights for each parent.")
        }
        return ["start": start, "returnNight": returnNight, "replacement": takerID, "returnReplacement": otherID,
                "firstNights": String(decoding: try JSONEncoder().encode(first), as: UTF8.self),
                "returnNights": String(decoding: try JSONEncoder().encode(second), as: UTF8.self)]
    }
}

/// Both views of the review describe the same civil nights and the same effective assignments.
struct SwapReviewPlan {
    struct Night: Identifiable {
        let id: String
        let date: Date
        let side: SwapSide
        let current: SwapSchedule.Night
        let proposed: CalendarMonthParent?
    }

    struct StayRange: Identifiable {
        let id: String
        let start: Date
        var end: Date
        let current: CalendarMonthParent?
        let proposed: CalendarMonthParent?
        let childIDs: Set<String>
    }

    struct ChangedNight: Identifiable {
        let id: String
        let date: Date
        let transitions: [Transition]
    }

    struct Transition: Identifiable {
        // A swap leg has one proposed caregiver for every selected child on this date.
        var id: String? { currentID }
        let currentID: String?
        let proposed: CalendarMonthParent
        let childNames: [String]
        let isSingleChildSubset: Bool
    }

    let nights: [Night]
    private let day: FamilyDay

    init(schedule: SwapSchedule, nights: SwapNights) {
        day = schedule.day
        self.nights = nights.giving.union(nights.taking).sorted().compactMap { key in
            guard let date = schedule.day.date(key) else { return nil }
            let side: SwapSide = nights.giving.contains(key) ? .cover : .returnNights
            return Night(id: key, date: date, side: side, current: schedule.night(on: date, for: side),
                         proposed: schedule.parent(for: side))
        }
    }

    /// A receipt describes the two agreed legs at submission, even after a later decision changes custody.
    init?(submitted record: FamilyRecord, day: FamilyDay, parents: [CalendarMonthParent], childNames: [String: String],
          deduplicateForDisplay: Bool = false) {
        guard let legs = SwapNights(payload: record.payload, deduplicateForDisplay: deduplicateForDisplay) else { return nil }
        let senderID = ScheduleRequestScope.senderID(for: record)
        let firstID = record.payload["replacement"]
        let returnID = record.payload["returnReplacement"]
        let firstParent = parents.first { !$0.id.isEmpty && $0.id == firstID }
        let returnParent = parents.first { !$0.id.isEmpty && $0.id == returnID }
        if !ScheduleRequestScope.isWithdrawnOrDeclinedSwap(record) {
            guard firstParent != nil, returnParent != nil, firstID != returnID,
                  senderID == firstID || senderID == returnID else { return nil }
        }
        self.day = day
        let ids = ScheduleRequestScope.childIDs(in: record)
        let children = ids.compactMap { childNames[$0] }
        let recipientID = ScheduleRequestScope.recordedRecipientID(for: record)
        let firstIsCover = returnID == senderID || (recipientID != nil && firstID == recipientID)
        // Each leg stores its receiving caregiver. Submission verifies every selected
        // child was with the opposite leg’s caregiver. A missing legacy ID stays nil.
        self.nights = legs.taking.union(legs.giving).sorted().compactMap { key in
            guard let date = day.date(key) else { return nil }
            let isFirst = legs.taking.contains(key)
            let group = SwapSchedule.CaregiverGroup(parent: isFirst ? returnParent : firstParent,
                                                    children: children, childIDs: Set(ids))
            return Night(id: key, date: date, side: isFirst == firstIsCover ? .cover : .returnNights,
                         current: SwapSchedule.Night(groups: [group], conflict: nil),
                         proposed: isFirst ? firstParent : returnParent)
        }
        guard nights.count == legs.taking.count + legs.giving.count else { return nil }
    }

    func count(for side: SwapSide) -> Int {
        nights.count { $0.side == side }
    }

    /// The saved leg supplies the destination. The effective schedule supplies each
    /// child's current overnight on that civil date, including later approved changes.
    func nightChanges(for record: FamilyRecord, roster: [CustodySetupChild],
                      timeline: CustodyTimeline, parents: [CalendarMonthParent]) -> [ChangedNight] {
        let children = ScheduleRequestScope.orderedChildren(for: record, roster: roster)
        return nights.compactMap { night in
            guard let proposed = night.proposed else { return nil }
            var groups: [(currentID: String?, names: [String])] = []
            for child in children {
                let owner = timeline.monthCustody(on: night.id, child: child.id).overnightOwner
                let currentID = parents.first { $0.id == owner || $0.caregiverID == owner }?.id ?? owner
                guard currentID != proposed.id else { continue }
                if let index = groups.firstIndex(where: { $0.currentID == currentID }) {
                    groups[index].names.append(child.name)
                } else {
                    groups.append((currentID, [child.name]))
                }
            }
            guard !groups.isEmpty else { return nil }
            let oneChildChanged = groups.count == 1 && groups[0].names.count == 1 && children.count > 1
            let transitions = groups.map {
                Transition(currentID: $0.currentID, proposed: proposed, childNames: $0.names,
                           isSingleChildSubset: oneChildChanged)
            }
            return ChangedNight(id: night.id, date: night.date, transitions: transitions)
        }
    }

    func ranges(for side: SwapSide) -> [StayRange] {
        var ranges: [StayRange] = []
        // Each caregiver has at most one group on a night. Compare its member IDs
        // before extending it, including if a schedule changed during review.
        var lastRangeByCaregiver: [String: Int] = [:]
        for night in nights where night.side == side {
            for group in night.current.groups {
                if let index = lastRangeByCaregiver[group.id],
                   ranges[index].childIDs == group.childIDs,
                   day.calendar.isDate(day.adding(1, to: ranges[index].end), inSameDayAs: night.date) {
                    ranges[index].end = night.date
                } else {
                    lastRangeByCaregiver[group.id] = ranges.count
                    ranges.append(StayRange(id: night.id + "/" + group.id, start: night.date, end: night.date,
                                            current: group.parent, proposed: night.proposed, childIDs: group.childIDs))
                }
            }
        }
        return ranges
    }
}

/// Schedule dates are local civil keys. An overnight can cover a long interval,
/// while a swap contains only the nights explicitly selected on either side.
private enum RequestDates {
    case span(ClosedRange<String>)
    case individual([String])

    init?(_ record: FamilyRecord, day: FamilyDay, children: Set<String>? = nil) {
        let payload = record.payload
        guard record.kind == "proposal", let start = payload["start"], day.date(start) != nil else { return nil }
        switch payload["type"] {
        case "swap":
            guard let swap = SwapNights(payload: payload) else { return nil }
            self = .individual(swap.giving.union(swap.taking).sorted())
        case "overnight":
            guard let plan = OvernightPlan(stored: record) else { return nil }
            let changes = plan.handoffChanges.filter { children?.contains($0.childID) ?? true }
            let boundaries = changes.flatMap { [$0.current?.date, $0.proposed?.date].compactMap { $0 } }
            self = .individual(Set(plan.dates).union(boundaries).sorted())
        case "exception":
            let end = payload["end"] ?? start
            guard end >= start, day.date(end) != nil else { return nil }
            self = .span(start...end)
        case "handoff":
            guard let original = payload["currentDate"], day.date(original) != nil else { return nil }
            let changed = (HandoffOvernightChange.stored(in: record) ?? []).filter { children?.contains($0.childID) ?? true }
            self = .individual(Set([original, start]).union(changed.map(\.date)).sorted())
        case "pickup", "cycle":
            self = .span(start...start)
        default:
            return nil
        }
    }

    func contains(_ key: String) -> Bool {
        switch self {
        case .span(let span): span.contains(key)
        case .individual(let dates): dates.contains(key)
        }
    }

    func firstIntersection(with other: Self) -> String? {
        switch (self, other) {
        case (.span(let a), .span(let b)):
            return a.overlaps(b) ? max(a.lowerBound, b.lowerBound) : nil
        case (.individual(let dates), _):
            return dates.first(where: other.contains)
        case (_, .individual(let dates)):
            return dates.first(where: contains)
        }
    }

    var earliest: String? {
        switch self {
        case .span(let span): span.lowerBound
        case .individual(let dates): dates.first
        }
    }
}

enum ScheduleRequestScope {
    static func reservationExplanation(for request: FamilyRecord) -> String {
        switch request.payload["type"] {
        case "swap": String(localized: "A swap is pending for this night.")
        case "exception", "overnight": String(localized: "An overnight change is pending for this night.")
        case "pickup": String(localized: "A pickup change is pending for this date.")
        case "dropoff": String(localized: "A drop-off change is pending for this date.")
        case "handoff":
            switch request.payload["direction"] {
            case "pickup": String(localized: "A pickup change is pending for this date.")
            case "dropoff": String(localized: "A drop-off change is pending for this date.")
            default: String(localized: "A pickup or drop-off change is pending for this date.")
            }
        default: String(localized: "A schedule request is pending for this date.")
        }
    }

    static func isWithdrawnOrDeclinedSwap(_ record: FamilyRecord) -> Bool {
        record.payload["type"] == "swap" && (record.payload["status"] == "withdrawn" || record.payload["status"] == "declined")
    }

    static func childIDs(in record: FamilyRecord) -> [String] {
        if let encoded = record.payload["childIDs"],
           let ids = try? JSONDecoder().decode([String].self, from: Data(encoded.utf8)), !ids.isEmpty {
            return ids
        }
        return record.payload["child"].map { [$0] } ?? []
    }

    static func childNames(for record: FamilyRecord, children: [FamilyRecord]) -> [String] {
        let snapshot = record.payload["childNames"].flatMap {
            try? JSONDecoder().decode([String: String].self, from: Data($0.utf8))
        } ?? [:]
        let indexed = Dictionary(uniqueKeysWithValues: children.map { ($0.id, $0) })
        return childIDs(in: record).map { id in
            if let child = indexed[id] { return child.childPickerName(in: children) }
            return PersonNameInput.givenName(firstName: nil, legacyName: snapshot[id]) ?? "Child"
        }
    }

    static func givenNames(for record: FamilyRecord, roster children: [CustodySetupChild]) -> (byID: [String: String], ordered: [String]) {
        let ordered = orderedChildren(for: record, roster: children)
        return (Dictionary(uniqueKeysWithValues: ordered.map { ($0.id, $0.name) }), ordered.map(\.name))
    }

    fileprivate static func orderedChildren(for record: FamilyRecord, roster children: [CustodySetupChild]) -> [(id: String, name: String)] {
        let ids = ScheduleRequestScope.childIDs(in: record)
        let affected = Set(ids)
        let roster = children.filter { affected.contains($0.id) }
        // The live roster supplies order and given names. Deleted members can
        // still be named in the saved proposal, in its original order.
        let names = Dictionary(zip(ids, childNames(for: record, children: [])), uniquingKeysWith: { first, _ in first })
        var seen = Set(roster.map(\.id))
        let missing = ids.filter { seen.insert($0).inserted }
        return roster.map { ($0.id, $0.firstName) } + missing.compactMap { id in names[id].map { (id, $0) } }
    }

    static func senderID(for record: FamilyRecord) -> String { record.payload["proposer"] ?? record.author }

    /// A proposal may outlive a membership. Retain the configured names alongside
    /// their stable IDs, without linking old records to someone who shares a name.
    @MainActor static func recordCaregiverNames(in proposal: inout FamilyRecord, store: AppStore) throws {
        guard let other = store.coParentID else { return }
        var participantIDs = [store.accountID, other]
        if proposal.payload["type"] == "handoff" {
            participantIDs += ["currentActor", "replacement", "source", "destination"].compactMap { proposal.payload[$0] }
            for change in HandoffOvernightChange.stored(in: proposal) ?? [] {
                participantIDs.append(contentsOf: [change.current, change.proposed])
            }
        }
        if let plan = OvernightPlan(stored: proposal) {
            participantIDs += plan.handoffChanges.flatMap { [$0.current?.actor, $0.proposed?.actor].compactMap { $0 } }
        }
        let names = Set(participantIDs).reduce(into: [String: String]()) { result, id in
            result[id] = store.caregiverDisplayName(for: id)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        proposal.payload["caregiverNames"] = String(decoding: try encoder.encode(names), as: UTF8.self)
        if proposal.payload["type"] == "cycle", store.organizerCalendarMembership?.calendarOrganizer != nil {
            let caregivers = CalendarMonthParent.family(in: store)
            let roleIDs = Dictionary(uniqueKeysWithValues: caregivers.map { ($0.id, $0.caregiverID) })
            proposal.payload["calendarCaregiverIDs"] = String(decoding: try encoder.encode(roleIDs), as: UTF8.self)
        }
    }

    @MainActor static func participantName(_ id: String?, in record: FamilyRecord, store: AppStore) -> String? {
        let names = record.payload["caregiverNames"].flatMap {
            try? JSONDecoder().decode([String: String].self, from: Data($0.utf8))
        }
        guard let id else { return nil }
        if let current = store.caregiverDisplayName(for: id) { return current }
        if id == record.author, let given = PersonNameInput.givenName(firstName: record.authorFirstName) { return given }
        return PersonNameInput.givenName(firstName: nil, legacyName: names?[id])
            ?? (id == record.author ? PersonNameInput.givenName(firstName: nil, legacyName: record.authorDisplayName) : nil)
    }

    static func recordedRecipientID(for record: FamilyRecord) -> String? {
        if let recipient = record.payload["recipient"], !recipient.isEmpty { return recipient }
        let sender = senderID(for: record)
        if record.payload["type"] == "swap",
           let recipient = [record.payload["replacement"], record.payload["returnReplacement"]].compactMap({ $0 }).first(where: { !$0.isEmpty && $0 != sender }) {
            return recipient
        }
        if record.payload["type"] == "cycle", let cycle = CustodyCycle.decode(record.payload) {
            if cycle.parentA == sender { return cycle.parentB }
            if cycle.parentB == sender { return cycle.parentA }
        }
        return nil
    }

    static func recipientID(for record: FamilyRecord, parents: [CalendarMonthParent]) -> String? {
        if let recorded = recordedRecipientID(for: record) { return recorded }
        // Older pending offers can still be reviewed by the other active parent.
        guard record.payload["status"] == "pending" else { return nil }
        return parents.first { $0.id != senderID(for: record) }?.id
    }

    /// Use the same named calendar colors on both parents' devices, including older receipts.
    @MainActor static func participants(for record: FamilyRecord, store: AppStore, cycle: CustodyCycle? = nil) -> [CalendarMonthParent] {
        let family = CalendarMonthParent.family(in: store)
        let ids: [String]
        if isWithdrawnOrDeclinedSwap(record) {
            ids = [record.payload["replacement"], record.payload["returnReplacement"]].compactMap { $0 }.filter { !$0.isEmpty }
        } else if let cycle {
            ids = [cycle.parentA, cycle.parentB]
        } else {
            ids = [senderID(for: record), recipientID(for: record, parents: family)].compactMap { $0 }
        }
        let savedRoles = record.payload["calendarCaregiverIDs"].flatMap { try? JSONDecoder().decode([String: String].self, from: Data($0.utf8)) }
        return ids.map { id in
            let member = family.first { $0.id == id }
            let name = participantName(id, in: record, store: store) ?? member?.name ?? "Parent"
            return CalendarMonthParent(id: id, name: name, isSelf: id == store.accountID, isSage: member?.isSage ?? (id != ids.min()),
                                       roleID: member?.roleID ?? savedRoles?[id])
        }
    }

    enum Direction: Equatable {
        case incoming(senderID: String)
        case outgoing(recipientID: String?)
        case other

        var isIncoming: Bool {
            if case .incoming = self { return true }
            return false
        }
    }

    static func direction(for record: FamilyRecord, accountID: String, parents: [CalendarMonthParent]) -> Direction {
        let sender = senderID(for: record)
        let recipient = recipientID(for: record, parents: parents)
        if accountID == sender { return .outgoing(recipientID: recipient) }
        if accountID == recipient { return .incoming(senderID: sender) }
        return .other
    }

    static func typeName(for record: FamilyRecord) -> String {
        ScheduleRequestType(record: record)?.title ?? String(localized: "Schedule request")
    }

    static func statusLabel(for record: FamilyRecord, parents: [CalendarMonthParent]) -> String {
        if let outcome = record.payload["status"].flatMap(ScheduleHistoryOutcome.init(rawValue:)) { return outcome.title }
        if record.payload["status"] == "pending" {
            let recipient = recipientID(for: record, parents: parents)
            return "Waiting for " + (parents.first { $0.id == recipient }?.name ?? "Co-parent")
        }
        return String(localized: "Schedule request")
    }

    static func dateSummary(for record: FamilyRecord, day: FamilyDay, locale: Locale = .autoupdatingCurrent) -> String {
        guard record.kind == "proposal", let start = record.payload["start"].flatMap(day.date) else { return "" }
        let count: Int
        if record.payload["type"] == "swap" {
            // A compact title counts each recorded civil date once, even if both legs mention it.
            guard let legs = SwapNights.recordedLegs(in: record.payload) else { return "" }
            let dates = Set(legs.taking).union(legs.giving)
            guard dates.allSatisfy({ day.date($0) != nil }) else { return "" }
            count = dates.count
        } else if let plan = OvernightPlan(stored: record) {
            if plan.dates.count > 1 { return String(localized: "\(plan.dates.count) nights", locale: locale) }
            count = 1
        } else if record.payload["type"] == "handoff" {
            guard let original = record.payload["currentDate"], day.date(original) != nil else { return "" }
            let nights = HandoffOvernightChange.stored(in: record)?.map(\.date) ?? []
            count = Set([original, record.payload["start"] ?? original]).union(nights).count
        } else {
            guard case let .span(span)? = RequestDates(record, day: day), let end = day.date(span.upperBound),
                  let days = day.calendar.dateComponents([.day], from: start, to: end).day else { return "" }
            count = days + 1
        }
        if count == 1 { return day.swapDateRange(from: start, through: start, locale: locale) }
        return String(localized: "\(count) days", locale: locale)
    }

    static func sortedPending(in records: [FamilyRecord], accountID: String, parents: [CalendarMonthParent], day: FamilyDay) -> [FamilyRecord] {
        let pending = records.compactMap { record -> (record: FamilyRecord, incoming: Bool, earliest: String?)? in
            guard record.kind == "proposal", record.payload["status"] == "pending", record.initialRotationReviewID == nil else { return nil }
            return (record, direction(for: record, accountID: accountID, parents: parents).isIncoming,
                    RequestDates(record, day: day)?.earliest)
        }
        return pending.sorted { lhs, rhs in
            if lhs.incoming != rhs.incoming { return lhs.incoming }
            if let left = lhs.earliest, let right = rhs.earliest, left != right { return left < right }
            if (lhs.earliest != nil) != (rhs.earliest != nil) { return lhs.earliest != nil }
            return (lhs.record.createdAt, lhs.record.id) < (rhs.record.createdAt, rhs.record.id)
        }.map(\.record)
    }

    private static func reserved(_ record: FamilyRecord, excluding requestID: String?, day: FamilyDay,
                                 children: Set<String>? = nil) -> RequestDates? {
        guard record.payload["status"] == "pending", record.id != requestID, record.payload["type"] != "cycle" else { return nil }
        if ["handoff", "overnight"].contains(record.payload["type"]), let children, children.isDisjoint(with: childIDs(in: record)) { return nil }
        return RequestDates(record, day: day, children: children)
    }

    static func pending(on key: String, in records: [FamilyRecord], excluding requestID: String? = nil,
                        day: FamilyDay, children: Set<String>? = nil) -> FamilyRecord? {
        firstReservedDate(in: [key], records: records, excluding: requestID, day: day, children: children)?.request
    }

    static func firstReservedDate(in dates: Set<String>, records: [FamilyRecord], excluding requestID: String? = nil,
                                  day: FamilyDay, children: Set<String>? = nil) -> (date: String, request: FamilyRecord)? {
        firstOverlap(.individual(dates.sorted()), records: records, excluding: requestID, day: day, children: children)
    }

    static func firstOverlap(for candidate: FamilyRecord, records: [FamilyRecord], day: FamilyDay) -> (date: String, request: FamilyRecord)? {
        guard candidate.payload["type"] != "cycle", let dates = RequestDates(candidate, day: day) else { return nil }
        let candidateIsHandoff = candidate.payload["type"] == "handoff"
        let candidateChildren = Set(childIDs(in: candidate))
        let candidateChanges = HandoffOvernightChange.stored(in: candidate) ?? []
        return records.compactMap { other -> (date: String, request: FamilyRecord)? in
            guard let reserved = reserved(other, excluding: candidate.id, day: day) else { return nil }
            let otherIsHandoff = other.payload["type"] == "handoff"
            if candidate.payload["type"] == "overnight" || other.payload["type"] == "overnight" {
                return overnightOverlap(candidate, other, day: day).map { ($0, other) }
            }
            if !candidateIsHandoff && !otherIsHandoff {
                return dates.firstIntersection(with: reserved).map { ($0, other) }
            }
            let shared = candidateChildren.intersection(childIDs(in: other))
            guard !shared.isEmpty else { return nil }
            var first: String?
            let refs = candidateIsHandoff && otherIsHandoff ? ScheduledHandoff.references(in: candidate) : nil
            let otherRefs = refs != nil ? ScheduledHandoff.references(in: other) : nil
            let otherChanges = HandoffOvernightChange.stored(in: other) ?? []
            for child in shared {
                guard let a = RequestDates(candidate, day: day, children: [child]),
                      let b = RequestDates(other, day: day, children: [child]) else { continue }
                var intersect: String?
                if candidateIsHandoff && otherIsHandoff {
                    if candidate.payload["occurrenceDate"] == other.payload["occurrenceDate"],
                       let original = refs?[child], otherRefs?[child] == original {
                        intersect = a.firstIntersection(with: b)
                    } else {
                        // Separate transports can share a date. A combined proposal also
                        // reserves the specific child's overnight covered by that date.
                        let nights = candidateChanges.filter { $0.childID == child && b.contains($0.date) }
                            + otherChanges.filter { $0.childID == child && a.contains($0.date) }
                        intersect = nights.map(\.date).min()
                    }
                } else {
                    intersect = a.firstIntersection(with: b)
                }
                if let intersect { first = min(first ?? intersect, intersect) }
            }
            return first.map { ($0, other) }
        }.min { ($0.date, $0.request.createdAt, $0.request.id) < ($1.date, $1.request.createdAt, $1.request.id) }
    }

    static func overnightReservation(on date: String, children: Set<String>, in records: [FamilyRecord],
                                     excluding requestID: String?, day: FamilyDay) -> FamilyRecord? {
        records.filter { request in
            guard request.kind == "proposal", request.id != requestID, request.payload["status"] == "pending",
                  request.payload["type"] != "cycle" else { return false }
            let shared = children.intersection(childIDs(in: request))
            guard !shared.isEmpty else { return false }
            if request.payload["type"] == "handoff" {
                return HandoffOvernightChange.stored(in: request)?.contains { $0.date == date && shared.contains($0.childID) } == true
            }
            return RequestDates(request, day: day, children: shared)?.contains(date) == true
        }.min { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    }

    /// Legacy swaps reserve their dates family-wide against other legacy proposals.
    /// A standalone overnight is scoped to the selected children, changed nights and physical transfers.
    private static func overnightOverlap(_ lhs: FamilyRecord, _ rhs: FamilyRecord, day: FamilyDay) -> String? {
        let standalone = lhs.payload["type"] == "overnight" ? lhs : rhs
        let other = standalone.id == lhs.id ? rhs : lhs
        guard let plan = OvernightPlan(stored: standalone) else { return nil }
        let shared = Set(plan.childIDs).intersection(childIDs(in: other))
        guard !shared.isEmpty else { return nil }
        var conflicts = Set<String>()
        for child in shared {
            let changes = plan.handoffChanges.filter { $0.childID == child }
            if other.payload["type"] == "handoff" {
                let childNights = HandoffOvernightChange.stored(in: other)?.filter { $0.childID == child }.map(\.date) ?? []
                conflicts.formUnion(Set(plan.dates).intersection(childNights))
                let reference = ScheduledHandoff.references(in: other)?[child]
                for change in changes {
                    if [change.current, change.proposed].compactMap({ $0 }).contains(where: {
                        $0.anchor == other.payload["occurrenceDate"] && $0.reference == reference
                    }), let date = change.current?.date ?? change.proposed?.date { conflicts.insert(date) }
                }
            } else if let a = RequestDates(standalone, day: day, children: [child]),
                      let b = RequestDates(other, day: day, children: [child]),
                      let date = a.firstIntersection(with: b) {
                conflicts.insert(date)
            }
        }
        return conflicts.min()
    }

    private static func firstOverlap(_ dates: RequestDates, records: [FamilyRecord], excluding requestID: String?,
                                     day: FamilyDay, children: Set<String>?) -> (date: String, request: FamilyRecord)? {
        records.compactMap { record -> (date: String, request: FamilyRecord)? in
            guard let held = reserved(record, excluding: requestID, day: day, children: children), let date = held.firstIntersection(with: dates) else { return nil }
            return (date, record)
        }.min { ($0.date, $0.request.createdAt, $0.request.id) < ($1.date, $1.request.createdAt, $1.request.id) }
    }

    static func pending(in records: [FamilyRecord], on key: String, children: [String], day: FamilyDay,
                        includeOvernightBoundaryHandoffs: Bool = true) -> [FamilyRecord] {
        let ids = Set(children)
        return records.filter { record in
            guard record.kind == "proposal", record.payload["status"] == "pending", record.initialRotationReviewID == nil,
                  !ids.isDisjoint(with: childIDs(in: record)) else { return false }
            if record.payload["type"] == "cycle", let start = record.payload["start"] { return key >= start }
            if !includeOvernightBoundaryHandoffs, let plan = OvernightPlan(stored: record) {
                return plan.overnightChanges.contains { $0.date == key && ids.contains($0.childID) }
            }
            return RequestDates(record, day: day, children: ids)?.contains(key) == true
        }.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    }

    static func pending(in records: [FamilyRecord], for stay: CustodyStay, children: [String], day: FamilyDay) -> [FamilyRecord] {
        let ids = Set(children)
        let first = day.key(stay.start)
        // The next overnight can change the departure pickup for this stay.
        let last = stay.end.map { day.key(day.adding(1, to: $0)) } ?? "9999-12-31"
        return records.filter { record in
            guard record.kind == "proposal", record.payload["status"] == "pending", !ids.isDisjoint(with: childIDs(in: record)) else { return false }
            if record.payload["type"] == "cycle" { return false }
            return RequestDates(record, day: day, children: ids)?.firstIntersection(with: .span(first...last)) != nil
        }.sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }
    }
}
