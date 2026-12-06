import Foundation

enum ScheduleHistoryOutcome: String, CaseIterable {
    case accepted = "approved"
    case declined
    case withdrawn

    var title: String {
        switch self {
        case .accepted: String(localized: "Accepted")
        case .declined: String(localized: "Declined")
        case .withdrawn: String(localized: "Withdrawn")
        }
    }
}

enum ScheduleRequestType: String, CaseIterable {
    case swap
    case overnight = "exception"
    case pickup
    case dropoff
    case pickupAndOvernight, dropoffAndOvernight
    case cycle

    init?(record: FamilyRecord) {
        if record.payload["type"] == "overnight" {
            self = .overnight
        } else if record.payload["type"] == "handoff" {
            let dropoff = record.payload["direction"] == "dropoff"
            if record.payload["overnightChanges"] != nil { self = dropoff ? .dropoffAndOvernight : .pickupAndOvernight }
            else { self = dropoff ? .dropoff : .pickup }
        } else {
            guard let value = record.payload["type"].flatMap(Self.init(rawValue:)) else { return nil }
            self = value
        }
    }

    var title: String {
        switch self {
        case .swap: String(localized: "Swap")
        case .overnight: String(localized: "Overnight change")
        case .pickup: String(localized: "Pickup change")
        case .dropoff: String(localized: "Drop-off change")
        case .pickupAndOvernight: String(localized: "Pickup and overnight")
        case .dropoffAndOvernight: String(localized: "Drop-off and overnight")
        case .cycle: String(localized: "Schedule change")
        }
    }
}

struct ScheduleHistoryFilters: Equatable {
    var outcome: ScheduleHistoryOutcome?
    var type: ScheduleRequestType?
    var childID: String?

    var activeCount: Int { [outcome != nil, type != nil, childID != nil].count { $0 } }

    fileprivate func matches(_ record: FamilyRecord) -> Bool {
        guard let status = record.payload["status"].flatMap(ScheduleHistoryOutcome.init(rawValue:)) else { return false }
        if let outcome, outcome != status { return false }
        if let type, ScheduleRequestType(record: record) != type { return false }
        if let childID, !ScheduleRequestScope.childIDs(in: record).contains(childID) { return false }
        return true
    }
}

struct ScheduleHistoryDay: Identifiable {
    let id: String
    let date: Date?
    let records: [FamilyRecord]
}

struct ScheduleHistoryMonth: Identifiable {
    let id: String
    let date: Date?
    let days: [ScheduleHistoryDay]
    var count: Int { days.reduce(0) { $0 + $1.records.count } }
}

enum ScheduleRequestHistory {
    static func months(in records: [FamilyRecord], filters: ScheduleHistoryFilters, day: FamilyDay) -> [ScheduleHistoryMonth] {
        // A retried submission or refreshed snapshot retains the proposal ID. Independent
        // requests can have identical children, dates and terms.
        let proposals = records.lazy.filter { $0.kind == "proposal" }
        let byID = Dictionary(proposals.map { ($0.id, $0) }, uniquingKeysWith: { previous, next in
            if previous.revision != next.revision { return previous.revision > next.revision ? previous : next }
            return (previous.resolvedAt ?? .distantPast) >= (next.resolvedAt ?? .distantPast) ? previous : next
        })
        // Each member record applies the accepted rotation to one child. History
        // shows one decision even when the review covers several siblings.
        let matches = byID.values.filter(filters.matches)
        let decisions = Dictionary(matches.map { ($0.initialRotationReviewID ?? $0.id, $0) },
                                   uniquingKeysWith: { $0.id < $1.id ? $0 : $1 })
        let byDay = Dictionary(grouping: decisions.values) { record in
            record.resolvedAt.map { day.calendar.startOfDay(for: $0) }
        }
        let dates = byDay.map { date, items in
            ScheduleHistoryDay(id: date.map(day.key) ?? "undated", date: date, records: items.sorted {
                ($0.resolvedAt ?? .distantPast, $0.id) > ($1.resolvedAt ?? .distantPast, $1.id)
            })
        }
        let byMonth = Dictionary(grouping: dates) { group in
            group.date.flatMap { day.calendar.dateInterval(of: .month, for: $0)?.start }
        }
        return byMonth.map { month, dates in
            ScheduleHistoryMonth(id: month.map { String(day.key($0).prefix(7)) } ?? "undated", date: month,
                                 days: dates.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) })
        }
        .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }
}
