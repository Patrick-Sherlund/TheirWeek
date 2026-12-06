import Foundation

enum HandoffDirection: String, Hashable {
    case pickup, dropoff

    func unassignedDriverLabel(locale: Locale) -> String {
        switch self {
        case .pickup: String(localized: "No one assigned to pick up", locale: locale)
        case .dropoff: String(localized: "No one assigned to drop off", locale: locale)
        }
    }
}

struct HandoffValues: Hashable {
    var date: String
    var minute: Int?
    var location: String
    var actorID: String

    init(date: String, minute: Int?, location: String, actorID: String) {
        self.date = date
        self.minute = minute
        self.location = location.trimmed
        self.actorID = actorID
    }

    init?(proposal: FamilyRecord, current: Bool = false) {
        let fields = proposal.payload
        guard fields["type"] == "handoff", let date = fields[current ? "currentDate" : "start"],
              let actor = fields[current ? "currentActor" : "replacement"], !actor.isEmpty else { return nil }
        let minuteKey = current ? "currentMinute" : "pickupMinute"
        let minute = fields[minuteKey].flatMap(Int.init)
        if fields[minuteKey] != nil, minute.map({ (0..<1440).contains($0) }) != true { return nil }
        self.init(date: date, minute: minute, location: fields[current ? "currentLocation" : "location"] ?? "", actorID: actor)
    }
}

/// References remain anchored to the original agreed records even after a subset is moved.
struct ScheduledHandoff: Identifiable, Hashable {
    let anchor: String
    let direction: HandoffDirection
    let sourceID: String?
    let recipientID: String
    let zone: TimeZone
    let isIndependent: Bool
    let occurrenceGroup: String
    /// The editor has a default actor for a timed rotation. Only an explicit driver is a transport assignment.
    var hasRecordedDriver = true
    var acceptedEdits: [String: String] = [:]
    var current: HandoffValues
    var childIDs: [String]
    var references: [String: String]

    var counterpartID: String? { direction == .pickup ? sourceID : recipientID }
    var acceptedEditID: String? { childIDs.lazy.compactMap { acceptedEdits[$0] }.first }

    var drivingDirection: HandoffDirection {
        guard hasRecordedDriver, !isIndependent else { return direction }
        if current.actorID == sourceID { return .dropoff }
        if current.actorID == recipientID { return .pickup }
        return direction
    }

    var id: String {
        let records = childIDs.sorted().map { $0 + "=" + (references[$0] ?? "") + ":" + (acceptedEdits[$0] ?? "") }
        return ([anchor] + records).joined(separator: "|")
    }

    /// Rotations are saved per child, while an independent pickup or an
    /// accepted change can have one explicit occurrence ID.
    struct Group: Hashable {
        let anchor: String
        let provenance: String
        let direction: HandoffDirection
        let sourceID: String?
        let destination: String
        let values: HandoffValues
        let zone: TimeZone
    }

    var group: Group {
        Group(anchor: anchor, provenance: occurrenceGroup, direction: direction,
              sourceID: sourceID, destination: recipientID, values: current, zone: zone)
    }

    var scheduledInstant: Date? {
        let day = FamilyDay(zone: zone)
        guard let minute = current.minute, let date = day.date(current.date) else { return nil }
        return day.time(on: date, minute: minute)
    }

    /// Order untimed transfers after the recorded times on their local day,
    /// before a timed transfer at the following midnight.
    var chronologicalOrder: (instant: Date, timed: Int) {
        if let instant = scheduledInstant { return (instant, 1) }
        let clock = FamilyDay(zone: zone)
        let endOfDay = clock.date(current.date).map { clock.adding(1, to: $0) }
        return (endOfDay ?? .distantFuture, 0)
    }

    func isUpcoming(at now: Date) -> Bool {
        if let instant = scheduledInstant { return instant >= now }
        // A handoff without a recorded time remains upcoming on its local date.
        return current.date >= FamilyDay(zone: zone).key(now)
    }

    func matches(_ request: FamilyRecord) -> Bool {
        guard anchor == request.payload["occurrenceDate"], let refs = Self.references(in: request),
              !refs.isEmpty else { return false }
        return refs.allSatisfy { references[$0.key] == $0.value }
    }

    static func references(in request: FamilyRecord) -> [String: String]? {
        request.payload["occurrenceRefs"].flatMap {
            try? JSONDecoder().decode([String: String].self, from: Data($0.utf8))
        }
    }

    func proposalFields(proposed: HandoffValues, children: [String], overnightChanges: [HandoffOvernightChange] = []) throws -> [String: String] {
        let selected = Set(children)
        guard let first = children.first, selected.count == children.count, selected.isSubset(of: Set(childIDs)),
              selected.isSubset(of: Set(references.keys)) else {
            throw WeekError("Select children on this handoff.")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var fields = ["type": "handoff", "title": direction == .pickup ? "Pickup change" : "Drop-off change",
                      "direction": direction.rawValue, "destination": recipientID, "occurrenceDate": anchor, "handoffZone": zone.identifier,
                      "occurrenceRefs": String(decoding: try encoder.encode(references.filter { selected.contains($0.key) }), as: UTF8.self),
                      "child": first, "childIDs": String(decoding: try encoder.encode(children), as: UTF8.self),
                      "currentDate": current.date, "currentActor": current.actorID,
                      "start": proposed.date, "replacement": proposed.actorID]
        fields["source"] = sourceID
        fields["currentMinute"] = current.minute.map(String.init)
        fields["pickupMinute"] = proposed.minute.map(String.init)
        if !current.location.isEmpty { fields["currentLocation"] = current.location }
        if !proposed.location.trimmed.isEmpty { fields["location"] = proposed.location.trimmed }
        if !overnightChanges.isEmpty {
            fields["overnightChanges"] = String(decoding: try encoder.encode(overnightChanges), as: UTF8.self)
            fields["title"] = direction == .pickup ? "Pickup and overnight" : "Drop-off and overnight"
            try HandoffOvernightChange.validateSize(of: fields)
        }
        return fields
    }
}

/// The terms both parents review. Each entry describes one child's agreed and proposed civil night.
struct HandoffOvernightChange: Hashable, Codable {
    let childID: String
    let date: String
    let current: String
    let proposed: String

    static func stored(in record: FamilyRecord) -> [Self]? {
        guard record.payload["type"] == "handoff", let encoded = record.payload["overnightChanges"] else { return nil }
        return try? JSONDecoder().decode([Self].self, from: Data(encoded.utf8))
    }

    /// put_record uses PostgreSQL's 64 KiB limit on the serialized record.
    static func validateSize(of payload: [String: String]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let compact = try encoder.encode(payload)
        let spacesInJSONB = payload.count + max(0, payload.count - 1)
        guard compact.count + spacesInJSONB <= 65_536 else {
            throw WeekError("This move is too large for one schedule request. Choose a closer handoff date.")
        }
    }

    static func grouped(_ changes: [Self], day: FamilyDay) -> [HandoffOvernightGroup] {
        struct Transition: Hashable {
            let current: String
            let proposed: String
        }
        struct Scope: Hashable {
            let transition: Transition
            let children: [String]
        }
        var ranges = [HandoffOvernightGroup]()
        var latest = [Scope: Int]()
        let byDate = Dictionary(grouping: changes, by: \.date)
        for key in byDate.keys.sorted() {
            guard let date = day.date(key), let entries = byDate[key] else { continue }
            let previous = day.key(day.adding(-1, to: date))
            let transfers = Dictionary(grouping: entries) { Transition(current: $0.current, proposed: $0.proposed) }
            for transfer in transfers.keys.sorted(by: { ($0.current, $0.proposed) < ($1.current, $1.proposed) }) {
                let children = Set(transfers[transfer, default: []].map(\.childID)).sorted()
                let scope = Scope(transition: transfer, children: children)
                if let index = latest[scope], ranges[index].dates.last == previous {
                    ranges[index].dates.append(key)
                } else {
                    latest[scope] = ranges.count
                    ranges.append(.init(dates: [key], childIDs: children, current: transfer.current, proposed: transfer.proposed))
                }
            }
        }
        return ranges
    }
}

struct HandoffOvernightGroup: Hashable {
    var dates: [String]
    let childIDs: [String]
    let current: String
    let proposed: String
}

enum HandoffIssue: Equatable {
    case overnight(date: String, children: [String], agreed: String, wouldBe: String?)
    case unavailable(String)

    var message: String {
        switch self {
        case .overnight(let date, _, _, _): "The proposed handoff would change the overnight on \(date)."
        case .unavailable(let message): message
        }
    }
}

/// An approved edit replaces only the referenced physical occurrence for that child.
struct HandoffEditIndex {
    struct Key: Hashable {
        let anchor: String
        let reference: String
    }
    private struct Edit {
        let record: FamilyRecord
        let change: OvernightHandoffChange?
    }
    private var latest = [String: [Key: Edit]]()
    private var overnightEdits = [String: [Key: Edit]]()
    private var added = [String: [String: [OvernightHandoffTerm]]]()
    private var anchored = [String: Set<String>]()
    private var arrivals = [String: [String: Set<String>]]()

    init(approvedNewestFirst: [FamilyRecord]) {
        for record in approvedNewestFirst {
            if let plan = OvernightPlan(stored: record) {
                for change in plan.handoffChanges {
                    guard let term = change.current ?? change.proposed else { continue }
                    let child = change.childID
                    if change.current == nil, let addition = change.proposed {
                        added[child, default: [:]][term.anchor, default: []].append(addition)
                    }
                    register(child: child, key: Key(anchor: term.anchor, reference: term.reference),
                             arrival: change.proposed?.date, edit: Edit(record: record, change: change))
                    if let previous = change.current?.date { anchored[child, default: []].insert(previous) }
                }
            } else if record.payload["type"] == "handoff", let anchor = record.payload["occurrenceDate"],
                      let refs = ScheduledHandoff.references(in: record), let values = HandoffValues(proposal: record) {
                for (child, reference) in refs {
                    register(child: child, key: Key(anchor: anchor, reference: reference),
                             arrival: values.date, edit: Edit(record: record, change: nil))
                }
            }
        }
    }

    private mutating func register(child: String, key: Key, arrival: String?, edit: Edit) {
        if edit.change != nil, overnightEdits[child]?[key] == nil { overnightEdits[child, default: [:]][key] = edit }
        guard latest[child]?[key] == nil else { return }
        latest[child, default: [:]][key] = edit
        anchored[child, default: []].insert(key.anchor)
        if let arrival { arrivals[child, default: [:]][arrival, default: []].insert(key.anchor) }
    }

    func additions(anchoredOn key: String, child: String, structuralRevision: Int) -> [OvernightHandoffTerm] {
        (added[child]?[key] ?? []).filter { term in
            let record = overnightEdits[child]?[Key(anchor: key, reference: term.reference)]?.record
            return (Int(record?.payload["baseRevision"] ?? "") ?? 0) >= structuralRevision
        }
    }

    func applied(to handoff: ScheduledHandoff, child: String, structuralRevision: Int) -> ScheduledHandoff? {
        guard let ref = handoff.references[child] else { return handoff }
        let key = Key(anchor: handoff.anchor, reference: ref)
        var changed = handoff
        if let overnight = overnightEdits[child]?[key],
           (Int(overnight.record.payload["baseRevision"] ?? "") ?? 0) >= structuralRevision {
            guard let proposed = overnight.change?.proposed?.occurrence(child: child, agreementID: overnight.record.id,
                                                                          group: handoff.occurrenceGroup) else { return nil }
            changed = proposed
        }
        guard let edit = latest[child]?[key], edit.change == nil else { return changed }
        let payload = edit.record.payload
        guard payload["direction"] == changed.direction.rawValue, payload["source"] == changed.sourceID,
              payload["destination"] == changed.recipientID, let values = HandoffValues(proposal: edit.record) else { return changed }
        changed.current = values
        changed.hasRecordedDriver = true
        changed.acceptedEdits[child] = edit.record.id
        return changed
    }

    func record(child: String, anchor: String, reference: String) -> FamilyRecord? {
        latest[child]?[Key(anchor: anchor, reference: reference)]?.record
    }

    func anchors(arrivingOn date: String, child: String) -> Set<String> {
        arrivals[child]?[date] ?? []
    }

    func affects(date: String, child: String) -> Bool {
        anchored[child]?.contains(date) == true || arrivals[child]?[date] != nil
    }

    func arrivalDates(for child: String) -> [String] {
        arrivals[child]?.keys.map { $0 } ?? []
    }

    func anchorDates(for child: String) -> Set<String> {
        anchored[child] ?? []
    }
}
