import Foundation

/// Only this finalized agreement supplies the overnights. Subsequent agreements
/// can change the live calendar without changing this receipt.
struct AcceptedScheduleDates {
    struct Assignment: Identifiable {
        let parentID: String
        let childIDs: [String]
        var id: String { parentID }
    }

    struct Night: Identifiable {
        let id: String
        let date: Date
        let assignments: [Assignment]
    }

    struct Month: Identifiable {
        let id: String
        let start: Date
        let nights: [Night]
        let runs: [[Night]]
    }

    let childIDs: [String]
    let nights: [Night]
    let months: [Month]
    let canUseStrips: Bool

    init(record: FamilyRecord, day: FamilyDay) {
        let children = ScheduleRequestScope.childIDs(in: record)
        guard record.kind == "proposal", record.payload["type"] == "swap",
              record.payload["status"] == "approved", let agreed = SwapNights(payload: record.payload),
              let takingParent = record.payload["replacement"],
              let givingParent = record.payload["returnReplacement"] else {
            self.init(nights: [], childIDs: children, day: day, allowsStrips: false)
            return
        }

        // Both legs are stored with their own replacement caregiver. All child
        // IDs on a joint proposal participate in each of its explicit nights.
        let taking = Assignment(parentID: takingParent, childIDs: children)
        let giving = Assignment(parentID: givingParent, childIDs: children)
        let nights = agreed.taking.union(agreed.giving).sorted().compactMap { key -> Night? in
            guard let date = day.date(key) else { return nil }
            return Night(id: key, date: date, assignments: [agreed.taking.contains(key) ? taking : giving])
        }
        self.init(nights: nights, childIDs: children, day: day, allowsStrips: true)
    }

    init(cycle: CustodyCycle, childIDs: [String]) {
        let day = cycle.days
        guard cycle.isValid, let start = day.date(cycle.anchor) else {
            self.init(nights: [], childIDs: childIDs, day: day, allowsStrips: false)
            return
        }
        let nights = (0..<cycle.cycleLength).map { offset in
            let date = day.adding(offset, to: start)
            let assignments = cycle.holder(on: date).map { [Assignment(parentID: $0, childIDs: childIDs)] } ?? []
            return Night(id: day.key(date), date: date, assignments: assignments)
        }
        self.init(nights: nights, childIDs: childIDs, day: day, allowsStrips: false)
    }

    private init(nights: [Night], childIDs: [String], day: FamilyDay, allowsStrips: Bool) {
        self.nights = nights
        self.childIDs = childIDs
        canUseStrips = allowsStrips && !nights.isEmpty && Self.runs(nights, day: day).allSatisfy { $0.count > 1 } &&
            nights.allSatisfy { $0.assignments.count == 1 && $0.assignments.first?.childIDs == childIDs }
        let grouped = Dictionary(grouping: nights) { String($0.id.prefix(7)) }
        months = grouped.keys.sorted().compactMap { key in
            guard let dates = grouped[key], let first = dates.first else { return nil }
            return Month(id: key, start: first.date, nights: dates, runs: Self.runs(dates, day: day))
        }
    }

    private static func runs(_ nights: [Night], day: FamilyDay) -> [[Night]] {
        var runs: [[Night]] = []
        for night in nights {
            if let last = runs.last?.last,
               day.calendar.isDate(day.adding(1, to: last.date), inSameDayAs: night.date) {
                runs[runs.count - 1].append(night)
            } else {
                runs.append([night])
            }
        }
        return runs
    }
}
