import Foundation

/// The family's civil dates aligned to Sunday-based week rows.
struct CalendarMonthDates {
    let day: FamilyDay
    let start: Date
    let dayCount: Int
    let firstColumn: Int
    let firstSunday: Date

    var weekCount: Int { (firstColumn + dayCount + 6) / 7 }

    init?(containing date: Date, day: FamilyDay) {
        guard let start = day.calendar.dateInterval(of: .month, for: date)?.start,
              let count = day.calendar.range(of: .day, in: .month, for: start)?.count else { return nil }
        self.init(start: start, count: count, day: day)
    }

    init(start: Date, count: Int, day: FamilyDay) {
        self.day = day
        self.start = start
        self.dayCount = count
        firstColumn = day.calendar.component(.weekday, from: start) - 1
        firstSunday = day.adding(-firstColumn, to: start)
    }

    func date(at index: Int, includingLeadingDates: Bool = false) -> Date? {
        let firstIndex = includingLeadingDates ? 0 : firstColumn
        guard (firstIndex..<(firstColumn + dayCount)).contains(index) else { return nil }
        return day.adding(index, to: firstSunday)
    }
}

/// A projection of the visible children's records in the family's civil calendar.
struct CalendarMonth {
    struct Band: Hashable {
        let leadingOwner: String
        let trailingOwner: String
    }

    struct ChildNight {
        let childID: String
        let name: String
        let custody: DayCustody
        let band: Band?
    }

    struct Day: Identifiable {
        let date: Date
        let key: String
        let number: Int
        let nights: [ChildNight]
        let events: [CalendarOccurrence]
        fileprivate let familyChildren: [CustodySetupChild]

        var id: String { key }

        var overnightOwner: String? {
            guard let owner = nights.first?.custody.overnightOwner,
                  nights.allSatisfy({ $0.custody.overnightOwner == owner }) else { return nil }
            return owner
        }
        var isSplitNight: Bool {
            Set(nights.compactMap { $0.custody.overnightOwner }).count > 1
        }
        var sharedBand: Band? {
            guard let first = nights.first?.band, nights.allSatisfy({ $0.band == first }) else { return nil }
            return first
        }
        var isMixedDay: Bool {
            Set(nights.compactMap(\.band)).count > 1
        }
        var eventTitles: [String] { events.filter { !$0.value.isSchoolClosure }.map(\.value.title) }
        var closureAnnouncements: [String] {
            events.filter { $0.value.isSchoolClosure }.map {
                let names = $0.value.affectedNames(in: familyChildren)
                return names.isEmpty ? $0.value.displayTitle : "\($0.value.displayTitle), \(names.formatted(.list(type: .and)))"
            }
        }
        var hasEventDot: Bool { events.contains { !$0.value.isSchoolClosure } }
    }

    struct SplitRun: Equatable {
        let columns: ClosedRange<Int>
        let isIsolated: Bool
    }

    /// One occurrence clipped to the occupied columns of a single week.
    struct ClosureSegment: Identifiable {
        let id: String
        let columns: ClosedRange<Int>
        let title: String
        let affectedNames: [String]
        let familyChildCount: Int
        let showsSubset: Bool
    }

    struct Week: Identifiable {
        let id: Date
        let days: [Day?]
        let closureLanes: [[ClosureSegment]]
        let splitRuns: [SplitRun]
    }

    let start: Date
    /// Month projections retain their computed rows. A long stay creates a row only when displayed.
    struct Weeks: RandomAccessCollection {
        let startIndex = 0
        let endIndex: Int
        private let weekAt: (Int) -> Week

        init(_ rows: [Week]) {
            endIndex = rows.count
            weekAt = { rows[$0] }
        }

        init(count: Int, weekAt: @escaping (Int) -> Week) {
            endIndex = count
            self.weekAt = weekAt
        }

        subscript(index: Int) -> Week { weekAt(index) }
    }
    let weeks: Weeks
    private(set) var stayNights: ClosedRange<Date>?

    /// Stay details uses the agreed overnight bounds. A departure can be on the following morning.
    init(stay summary: FamilyCustodyStay, following: CustodyStay? = nil, viewedOn: Date? = nil, viewedWeekOnly: Bool = false) {
        let day = summary.days
        let stay = summary.stay
        let first = day.calendar.startOfDay(for: stay.start)
        let last = stay.end.map { day.calendar.startOfDay(for: $0) }
        // An ongoing stay shows the week the parent opened, without implying a final overnight.
        start = last == nil ? max(first, day.calendar.startOfDay(for: viewedOn ?? first)) : first
        let nextRange = following.map { next in
            day.calendar.startOfDay(for: next.start)...day.calendar.startOfDay(for: next.end ?? next.start)
        }
        let finalDate = nextRange?.upperBound ?? last ?? start
        let offset = day.calendar.dateComponents([.day], from: start, to: finalDate).day ?? 0
        let columns = viewedWeekOnly
            ? CalendarMonthDates(start: day.calendar.startOfDay(for: viewedOn ?? start), count: 1, day: day)
            : CalendarMonthDates(start: start, count: max(0, offset) + 1, day: day)
        let sunday = day.calendar.startOfDay(for: columns.firstSunday)
        let firstDisplayedNight = max(first, sunday)
        // An existing ongoing rotation supplies the visible week's assignments.
        // For an open-ended following stay only its first date has been established.
        let lastDisplayedNight = last ?? day.calendar.startOfDay(for: day.adding(6, to: sunday))
        let currentRange = firstDisplayedNight...max(firstDisplayedNight, lastDisplayedNight)
        stayNights = currentRange.lowerBound...max(currentRange.upperBound, finalDate)
        let scope = Self.childScope(summary.children, in: summary.children)
        let participants = scope.isEmpty ? [(id: "", name: "")] : scope
        func nights(with owner: String) -> [ChildNight] {
            let band = Band(leadingOwner: owner, trailingOwner: owner)
            return participants.map {
                ChildNight(childID: $0.id, name: $0.name, custody: DayCustody(holder: owner), band: band)
            }
        }
        let currentNights = nights(with: stay.parentID)
        let followingNights = following.map { nights(with: $0.parentID) } ?? []
        weeks = Weeks(count: columns.weekCount) { index in
            let sunday = day.adding(index * 7, to: columns.firstSunday)
            let days: [Day?] = (0..<7).map { column in
                let date = day.calendar.startOfDay(for: day.adding(column, to: sunday))
                let assigned = currentRange.contains(date) ? currentNights : (nextRange?.contains(date) == true ? followingNights : [])
                return Day(date: date, key: day.key(date), number: day.calendar.component(.day, from: date),
                           nights: assigned, events: [], familyChildren: summary.children)
            }
            return Week(id: sunday, days: days, closureLanes: [], splitRuns: [])
        }
    }

    func stayMonthHeading(day: FamilyDay, locale: Locale = .current, range: ClosedRange<Date>? = nil) -> String {
        let nights = range ?? stayNights ?? start...start
        let first = nights.lowerBound
        let last = nights.upperBound
        if day.calendar.isDate(first, equalTo: last, toGranularity: .month) {
            return day.format(first, style: .dateTime.month(.wide).year().locale(locale))
        }
        let style = Date.IntervalFormatStyle(locale: locale, calendar: day.calendar, timeZone: day.calendar.timeZone)
        return style.month(.abbreviated).year().format(first..<last)
    }

    /// Project the active draft onto the same date cells as Calendar. Draft bands describe
    /// the overnight assignment, independently of any clock time entered for the transfer.
    init(rotation: CustodyCycle, children: [CustodySetupChild], monthContaining: Date? = nil, previewNights: Int? = nil) {
        let day = rotation.days
        let isValid = rotation.isValid
        let columns: CalendarMonthDates
        if let monthContaining, let month = CalendarMonthDates(containing: monthContaining, day: day) {
            columns = month
        } else if isValid, let anchor = day.date(rotation.anchor) {
            // Standard cycles fit in a fortnight. Keep up to four weeks of a long custom
            // cycle on screen; Full cycle retains every stay.
            let nights = previewNights ?? min(rotation.cycleLength, 28)
            columns = CalendarMonthDates(start: anchor, count: nights, day: day)
        } else {
            start = day.calendar.startOfDay(for: monthContaining ?? .now)
            weeks = Weeks([])
            return
        }
        start = columns.start
        let scope = Self.childScope(children, in: children)
        let custodyScope = scope.isEmpty ? [(id: "", name: "")] : scope
        weeks = Weeks((0..<columns.weekCount).map { index in
            let firstColumn = index * 7
            let days: [Day?] = (firstColumn..<(firstColumn + 7)).map { column in
                guard let date = columns.date(at: column, includingLeadingDates: monthContaining == nil) else { return nil }
                let owner = isValid ? rotation.holder(on: date) : nil
                let band = owner.map { Band(leadingOwner: $0, trailingOwner: $0) }
                let nights = custodyScope.map { ChildNight(childID: $0.id, name: $0.name, custody: DayCustody(holder: owner), band: band) }
                return Day(date: date, key: day.key(date), number: day.calendar.component(.day, from: date),
                           nights: nights, events: [], familyChildren: children)
            }
            return Week(id: day.adding(firstColumn, to: columns.firstSunday), days: days, closureLanes: [], splitRuns: [])
        })
    }

    func rotationDateRangeLabel(day: FamilyDay, locale: Locale = .current) -> String? {
        guard let last = weeks.last?.days.compactMap({ $0?.date }).last else { return nil }
        let fullDate = Date.FormatStyle.dateTime.month(.abbreviated).day().year().locale(locale)
        let lastDate = day.format(last, style: fullDate)
        if day.calendar.isDate(start, inSameDayAs: last) { return lastDate }
        let sameYear = day.calendar.isDate(start, equalTo: last, toGranularity: .year)
        let firstDate = day.format(start, style: sameYear ? .dateTime.month(.abbreviated).day().locale(locale) : fullDate)
        return firstDate + " – " + lastDate
    }

    static func childScope(_ children: [CustodySetupChild], in roster: [CustodySetupChild]) -> [(id: String, name: String)] {
        children.map { ($0.id, $0.pickerName(in: roster)) }
    }

    init(containing date: Date, day: FamilyDay, children: [CustodySetupChild],
         familyChildren: [CustodySetupChild]? = nil, allChildren: Bool = true,
         records: [FamilyRecord], filter: String, custody: (String, Date) -> DayCustody) {
        let roster = familyChildren ?? children
        let scope = Self.childScope(children, in: roster)
        guard let columns = CalendarMonthDates(containing: date, day: day) else {
            start = day.calendar.startOfDay(for: date)
            weeks = Weeks([])
            return
        }
        let monthStart = columns.start
        let count = columns.dayCount
        let monthEnd = day.adding(count - 1, to: monthStart)
        start = monthStart
        let eventsByDate = EventSchedule.eventsByDate(in: monthStart...monthEnd, day: day, records: records,
                                                       childIDs: Set(scope.map(\.id)), filter: filter)

        // Families set up before child-specific schedules can still have an unscoped rotation.
        let custodyScope = scope.isEmpty ? [(id: "", name: "")] : scope
        // A family-zone pickup can cross midnight in the child's rotation zone.
        // Even the most distant civil zones differ by less than two days.
        let adjacentDays = 2
        let dates = (-adjacentDays..<(count + adjacentDays)).map { offset in day.adding(offset, to: monthStart) }
        let keys = dates.map(day.key)
        let childNights = custodyScope.map { child in
            Self.childNights(for: child, dates: dates, keys: keys, day: day, custody: custody)
        }
        let cells: [Day?] = (0..<(columns.weekCount * 7)).map { index in
            guard let date = columns.date(at: index) else { return nil }
            let number = index - columns.firstColumn + 1
            let key = day.key(date)
            let events = (eventsByDate[key] ?? []).sorted {
                ($0.value.allDay ? -1 : $0.value.minute, $0.value.title, $0.id) <
                ($1.value.allDay ? -1 : $1.value.minute, $1.value.title, $1.id)
            }
            let nights = childNights.map { $0[number - 1 + adjacentDays] }
            return Day(date: date, key: key, number: number, nights: nights, events: events, familyChildren: roster)
        }
        let assignments = cells.map { entry -> [String: Band]? in
            guard let entry, entry.isMixedDay else { return nil }
            return entry.nights.reduce(into: [String: Band]()) { owners, night in
                owners[night.childID] = night.band
            }
        }
        weeks = Weeks(stride(from: 0, to: cells.count, by: 7).map { index in
            let sunday = day.adding(index, to: columns.firstSunday)
            let days = Array(cells[index..<(index + 7)])
            return Week(id: sunday, days: days, closureLanes: Self.closureLanes(in: days, roster: roster, allChildren: allChildren),
                        splitRuns: Self.splitRuns(in: assignments, weekStart: index))
        })
    }

    private static func childNights(for child: (id: String, name: String), dates: [Date], keys: [String],
                                    day: FamilyDay, custody: (String, Date) -> DayCustody) -> [ChildNight] {
        var assignments: [(start: Date, nightIndex: Int, owner: String?)] = []
        let nights = dates.indices.map { index in
            let scheduled = custody(child.id, dates[index])
            let civil = FamilyDay(zone: scheduled.scheduleTimeZone ?? scheduled.timeZone ?? day.calendar.timeZone)
            let start = civil.date(keys[index]) ?? dates[index]
            let end = civil.calendar.startOfDay(for: civil.adding(1, to: start))
            let changesOwner = scheduled.incoming != nil && scheduled.holder != nil && scheduled.incoming != scheduled.holder
            return (schedule: scheduled, interval: DateInterval(start: start, end: end),
                    transfer: changesOwner ? scheduled.handoff : nil)
        }
        let displacedTransfers = nights.compactMap { night -> DateInterval? in
            guard let time = night.transfer, time < night.interval.start || time >= night.interval.end else { return nil }
            return DateInterval(start: min(night.interval.start, time), end: max(night.interval.end, time))
        }

        for (index, night) in nights.enumerated() {
            let schedule = night.schedule
            if index == 0 { assignments.append((night.interval.start, -1, schedule.holder)) }
            let previous = index > 0 ? nights[index - 1].schedule.overnightOwner : schedule.holder
            // Ordinary dates use the scheduled assignment at midnight. If a known handoff
            // crosses that midnight, keep following the recorded instants until it occurs.
            if night.transfer == nil, previous == schedule.overnightOwner,
               displacedTransfers.contains(where: { $0.start <= night.interval.start && night.interval.start < $0.end }) {
                continue
            }
            let start = night.transfer ?? night.interval.start
            assignments.append((start, index, schedule.overnightOwner))
        }
        // A changed pickup can arrive before the previous night's handoff. At the same instant
        // the later scheduled assignment takes effect, so only it accumulates time afterward.
        assignments.sort { ($0.start, $0.nightIndex) < ($1.start, $1.nightIndex) }

        return nights.map { night in
            var durations: [String: TimeInterval] = [:]
            var owners: [String] = []
            let interval = night.interval
            if night.schedule.overnightOwner != nil {
                for index in assignments.indices {
                    let assignment = assignments[index]
                    if assignment.start >= interval.end { break }
                    let nextStart = index + 1 < assignments.count ? assignments[index + 1].start : interval.end
                    let elapsed = min(nextStart, interval.end).timeIntervalSince(max(assignment.start, interval.start))
                    guard elapsed > 0, let owner = assignment.owner else { continue }
                    if durations[owner] == nil { owners.append(owner) }
                    durations[owner, default: 0] += elapsed
                }
            }
            let half = interval.duration / 2
            let band: Band?
            if let majority = owners.first(where: { durations[$0, default: 0] > half }) {
                band = Band(leadingOwner: majority, trailingOwner: majority)
            } else if owners.count == 2, owners.allSatisfy({ durations[$0] == half }) {
                band = Band(leadingOwner: owners[0], trailingOwner: owners[1])
            } else {
                band = nil
            }
            return ChildNight(childID: child.id, name: child.name, custody: night.schedule, band: band)
        }
    }

    private static func splitRuns(in assignments: [[String: Band]?], weekStart: Int) -> [SplitRun] {
        var runs = [SplitRun]()
        for column in 0..<7 {
            let index = weekStart + column
            guard let current = assignments[index] else { continue }
            let connectsBefore = index > 0 && assignments[index - 1] == current
            if column > 0, connectsBefore, let last = runs.last {
                runs[runs.count - 1] = SplitRun(columns: last.columns.lowerBound...column, isIsolated: false)
            } else {
                let connectsAfter = index + 1 < assignments.count && assignments[index + 1] == current
                runs.append(SplitRun(columns: column...column, isIsolated: !connectsBefore && !connectsAfter))
            }
        }
        return runs
    }

    private static func closureLanes(in days: [Day?], roster: [CustodySetupChild], allChildren: Bool) -> [[ClosureSegment]] {
        EventSchedule.rangeLanes(in: days.map { $0?.events ?? [] }, including: \.isSchoolClosure).map { lane in
            lane.map { span in
                let value = span.occurrence.value
                let names = value.affectedNames(in: roster)
                return ClosureSegment(id: span.occurrence.id, columns: span.columns, title: value.displayTitle,
                                      affectedNames: names, familyChildCount: roster.count,
                                      showsSubset: allChildren && names.count < roster.count)
            }
        }
    }
}
