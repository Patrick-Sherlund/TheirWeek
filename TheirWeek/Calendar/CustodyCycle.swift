import Foundation

enum CustodyPattern: String, Codable, CaseIterable, Identifiable {
    case twoTwoThree = "2–2–3", weekly = "Alternating weeks", twoTwoFiveFive = "2–2–5–5", custom = "Custom"
    var id: Self { self }
}

struct CustodyBlock: Codable, Equatable {
    var firstParent: Bool
    var days: Int
}

struct FamilyDay {
    let calendar: Calendar

    init(zone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        self.calendar = calendar
    }

    func key(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    func date(_ key: String) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3,
              let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
              self.key(date) == key else { return nil }
        return date
    }

    /// Month follows a single child's device-only rotation until a family schedule takes effect.
    func custodyDisplayCalendar(for childIDs: [String], deviceCycle: (String) -> CustodyCycle?) -> FamilyDay {
        guard childIDs.count <= 1, let cycle = deviceCycle(childIDs.first ?? "") else { return self }
        return cycle.days
    }

    /// Keep the year, month, and day when a grid and a schedule use different time zones.
    func dateMatching(_ date: Date, in source: FamilyDay) -> Date {
        guard calendar.timeZone != source.calendar.timeZone else { return date }
        return self.date(source.key(date)) ?? date
    }

    func adding(_ days: Int, to date: Date) -> Date {
        calendar.date(byAdding: .day, value: days, to: date) ?? date
    }

    func time(on day: Date, minute: Int) -> Date {
        let midnight = calendar.startOfDay(for: day)
        if minute == 0 { return midnight }
        return calendar.nextDate(after: midnight, matching: DateComponents(hour: minute / 60, minute: minute % 60),
                                 matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward) ?? midnight
    }
}

struct CustodyCycle: Codable, Equatable {
    var pattern: CustodyPattern
    var anchor: String
    var zoneID: String
    var parentA: String
    var parentB: String
    var startsWithA: Bool
    var alternateChoiceA: Bool
    var blocks: [CustodyBlock]
    var handoffMinute: Int?
    /// Older 2–2–3 agreements start at the anchor's position in a Monday-based week.
    var startsAtFirstBlock: Bool?
    /// A one-time pickup entered for the anchor date in the family's time zone.
    var initialPickupMinute: Int?
    var initialPickupLocation: String?
    var handoffLocation: String?
    /// When agreed explicitly, this adult handles transfers in either direction.
    var handlingParentID: String?

    var days: FamilyDay { FamilyDay(zone: TimeZone(identifier: zoneID) ?? .gmt) }
    var cycleLength: Int {
        pattern == .custom ? blocks.reduce(0) { $0 + max(0, $1.days) } : 14
    }

    func holder(on date: Date) -> String? {
        let day = days.calendar.startOfDay(for: date)
        guard let start = days.date(anchor),
              let delta = days.calendar.dateComponents([.day], from: start, to: day).day,
              delta >= 0 else { return nil }
        let weekday = (days.calendar.component(.weekday, from: start) + 5) % 7
        let position = (weekday + delta) % 14
        let weekdayToday = position % 7
        let holderA: Bool
        switch pattern {
        case .weekly:
            holderA = (delta / 7).isMultiple(of: 2) == startsWithA
        case .twoTwoThree:
            func firstOn(_ index: Int) -> Bool {
                let pairA = index % 7 < 2 || index % 7 >= 4
                return index < 7 ? pairA : !pairA
            }
            let phase = startsAtFirstBlock == true ? 0 : weekday
            holderA = (firstOn((phase + delta) % 14) == firstOn(phase)) == startsWithA
        case .twoTwoFiveFive:
            let mondayA = weekday < 2 ? startsWithA : (weekday < 4 ? !startsWithA : alternateChoiceA)
            let firstWeekendA = weekday >= 4 ? startsWithA : alternateChoiceA
            holderA = weekdayToday < 2 ? mondayA : (weekdayToday < 4 ? !mondayA : ((position < 7) == firstWeekendA))
        case .custom:
            guard cycleLength > 0 else { return nil }
            var index = delta % cycleLength
            for block in blocks where block.days > 0 {
                if index < block.days { return block.firstParent ? parentA : parentB }
                index -= block.days
            }
            return nil
        }
        return holderA ? parentA : parentB
    }

    func handoff(on date: Date) -> Date? {
        custody(on: date).handoff
    }

    struct PreviewInterval: Identifiable {
        var start: Date
        var end: Date
        let holder: String?
        var id: Date { start }
    }

    var previewIntervals: [PreviewInterval] {
        guard let first = days.date(anchor) else { return [] }
        var rows: [PreviewInterval] = []
        for offset in 0..<cycleLength {
            let date = days.adding(offset, to: first)
            let owner = holder(on: date)
            if !rows.isEmpty, rows[rows.count - 1].holder == owner {
                rows[rows.count - 1].end = date
            } else {
                rows.append(PreviewInterval(start: date, end: date, holder: owner))
            }
        }
        return rows
    }

    var isValid: Bool {
        guard TimeZone(identifier: zoneID) != nil, days.date(anchor) != nil,
              handoffMinute.map({ (0..<1440).contains($0) }) ?? true,
              initialPickupMinute.map({ (0..<1440).contains($0) }) ?? true else { return false }
        return pattern != .custom || ((1...14).contains(blocks.count) && blocks.allSatisfy { (1...28).contains($0.days) })
    }

    static func decode(_ payload: [String: String]) -> Self? {
        guard let text = payload["cycle"], let data = text.data(using: .utf8),
              let rule = try? JSONDecoder().decode(Self.self, from: data), rule.isValid else { return nil }
        return rule
    }

    func encoded() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }
}

extension FamilyDay {
    func fullDate(_ date: Date) -> String {
        format(date, style: .dateTime.weekday(.wide).month(.wide).day().year())
    }
    func format(_ date: Date, style: Date.FormatStyle) -> String {
        var formatter = style
        formatter.timeZone = calendar.timeZone
        return formatter.format(date)
    }
    func shortDate(_ date: Date) -> String { format(date, style: .dateTime.weekday(.abbreviated).month(.abbreviated).day()) }
    func clock(_ date: Date) -> String { format(date, style: .dateTime.hour().minute()) }
    func clock(_ date: Date, in sourceZone: TimeZone?) -> String {
        guard let sourceZone, sourceZone != calendar.timeZone else { return clock(date) }
        return FamilyDay(zone: sourceZone).format(date, style: .dateTime.hour().minute().timeZone(.specificName(.short)))
    }
}
