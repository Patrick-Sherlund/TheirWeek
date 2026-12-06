import Foundation

/// One physical occurrence for one child. Anchor and reference survive an accepted move.
struct OvernightHandoffTerm: Codable, Hashable {
    let anchor: String
    let reference: String
    var date: String
    let direction: String
    let source: String?
    let destination: String
    let actor: String
    let zone: String
    let location: String
    let minute: Int?

    init?(occurrence: ScheduledHandoff, child: String) {
        guard !occurrence.isIndependent, let reference = occurrence.references[child] else { return nil }
        self.anchor = occurrence.anchor
        self.reference = reference
        self.date = occurrence.current.date
        self.direction = occurrence.direction.rawValue
        self.source = occurrence.sourceID
        self.destination = occurrence.recipientID
        self.actor = occurrence.current.actorID
        self.zone = occurrence.zone.identifier
        self.location = occurrence.current.location
        self.minute = occurrence.current.minute
    }

    func occurrence(child: String, agreementID: String, group: String? = nil) -> ScheduledHandoff? {
        guard let direction = HandoffDirection(rawValue: direction), let zone = TimeZone(identifier: zone) else { return nil }
        return ScheduledHandoff(anchor: anchor, direction: direction, sourceID: source, recipientID: destination,
                                zone: zone, isIndependent: false, occurrenceGroup: group ?? (source == nil ? "initial" : "transition"), acceptedEdits: [child: agreementID],
                                current: HandoffValues(date: date, minute: minute, location: location, actorID: actor),
                                childIDs: [child], references: [child: reference])
    }
}

struct OvernightHandoffChange: Codable, Hashable {
    let childID: String
    let current: OvernightHandoffTerm?
    let proposed: OvernightHandoffTerm?
}

enum OvernightPlanIssue: LocalizedError {
    case reservation(date: String, request: FamilyRecord)
    case unassigned(child: String, date: String)
    case alreadyStays(child: String, date: String, caregiver: String)
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case let .reservation(date, request): return date + " · " + ScheduleRequestScope.reservationExplanation(for: request)
        case let .unassigned(_, date): return "There is no agreed overnight on " + date + "."
        case let .alreadyStays(_, date, _): return "A selected child already stays with the proposed caregiver on " + date + "."
        case let .unavailable(message): return message
        }
    }
}

struct OvernightPlan: Equatable {
    let childIDs: [String]
    let dates: [String]
    let caregiverID: String
    let overnightChanges: [HandoffOvernightChange]
    let handoffChanges: [OvernightHandoffChange]

    init(childIDs: [String], dates: [String], caregiverID: String, overnightChanges: [HandoffOvernightChange], handoffChanges: [OvernightHandoffChange]) {
        self.childIDs = childIDs
        self.dates = dates
        self.caregiverID = caregiverID
        self.overnightChanges = overnightChanges
        self.handoffChanges = handoffChanges
    }

    init?(stored record: FamilyRecord) {
        guard record.kind == "proposal", record.payload["type"] == "overnight" else { return nil }
        func decode<T: Decodable>(_ key: String) -> T? {
            record.payload[key].flatMap { try? JSONDecoder().decode(T.self, from: Data($0.utf8)) }
        }
        guard let ids: [String] = decode("childIDs"), !ids.isEmpty, Set(ids).count == ids.count,
              ids.first == record.payload["child"],
              let dates: [String] = decode("nights"), !dates.isEmpty, dates == Set(dates).sorted(),
              dates.first == record.payload["start"], let caregiver = record.payload["replacement"], !caregiver.isEmpty,
              let nights: [HandoffOvernightChange] = decode("overnightChanges"),
              let transfers: [OvernightHandoffChange] = decode("handoffChanges") else { return nil }
        self.init(childIDs: ids, dates: dates, caregiverID: caregiver, overnightChanges: nights, handoffChanges: transfers)
    }

    func fields() throws -> [String: String] {
        guard let firstChild = childIDs.first, let firstDate = dates.first else { throw WeekError("Choose children and nights.") }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        func encode<T: Encodable>(_ value: T) throws -> String {
            String(decoding: try encoder.encode(value), as: UTF8.self)
        }
        let fields = try ["type": "overnight", "title": "Overnight change", "child": firstChild,
                          "childIDs": encode(childIDs), "replacement": caregiverID,
                          "start": firstDate, "nights": encode(dates),
                          "overnightChanges": encode(overnightChanges), "handoffChanges": encode(handoffChanges)]
        do { try HandoffOvernightChange.validateSize(of: fields) }
        catch { throw WeekError("This proposal is too large for one request. Choose fewer nights.") }
        return fields
    }
}
