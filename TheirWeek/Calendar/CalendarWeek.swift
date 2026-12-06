import Foundation

/// The family's confirmed nights and recorded activities, projected onto seven civil dates.
struct CalendarWeek {
    struct OwnerGroup: Identifiable {
        let ownerID: String?
        var childIDs: [String]
        var names: [String]
        var id: String? { ownerID }
    }

    enum Item: Identifiable {
        case event(CalendarOccurrence)
        case handoff(ScheduledHandoff)

        var id: String {
            switch self {
            case .event(let event): "event|" + event.id
            case .handoff(let transfer): "handoff|" + transfer.id
            }
        }

        fileprivate func order(on date: Date, day: FamilyDay) -> (Int, Date, String, String) {
            switch self {
            case .event(let event):
                let value = event.value
                let startDay = day.date(value.date) ?? date
                if value.allDay || startDay < date { return (0, startDay, value.displayTitle, id) }
                return (1, day.eventTime(on: startDay, minute: value.minute), value.displayTitle, id)
            case .handoff(let handoff):
                return (handoff.scheduledInstant == nil ? 2 : 1, handoff.scheduledInstant ?? date, "", id)
            }
        }
    }

    struct Day: Identifiable {
        let date: Date
        let key: String
        let nights: [CalendarMonth.ChildNight]
        let owners: [OwnerGroup]
        let items: [Item]
        var id: String { key }
        var hasEvents: Bool {
            items.contains { if case .event = $0 { true } else { false } }
        }
    }

    let start: Date
    let end: Date
    let days: [Day]
    private let civil: FamilyDay
    private let childScope: [(id: String, name: String)]
    private let familyChildCount: Int

    init(containing selected: Date, day: FamilyDay, children: [CustodySetupChild], familyChildren: [CustodySetupChild],
         records: [FamilyRecord], filter: String, timeline: CustodyTimeline, deviceCycles: [String: CustodyCycle],
         includesAgenda: Bool = true) {
        let selectedDay = day.calendar.startOfDay(for: selected)
        let sunday = day.adding(1 - day.calendar.component(.weekday, from: selectedDay), to: selectedDay)
        let saturday = day.calendar.startOfDay(for: day.adding(6, to: sunday))
        let scope = CalendarMonth.childScope(children, in: familyChildren)
        let custodyScope = scope.isEmpty ? [(id: "", name: "")] : scope
        let childIDs = custodyScope.map(\.id)
        civil = day
        start = sunday
        end = saturday
        childScope = scope
        familyChildCount = familyChildren.count
        let events = includesAgenda ? EventSchedule.eventsByDate(in: sunday...saturday, day: day, records: records,
                                                                  childIDs: Set(scope.map(\.id)), filter: filter) : [:]
        let includesCustodyActivity = includesAgenda && (filter == "All" || filter == "Custody")
        var handoffsByDate: [String: [ScheduledHandoff]] = [:]
        if includesCustodyActivity {
            // A handoff entered in a different zone can fall on a neighboring family date.
            for offset in -2...8 {
                let key = day.key(day.adding(offset, to: sunday))
                for handoff in timeline.handoffs(on: key, childIDs: childIDs, deviceCycles: deviceCycles) {
                    let displayedDate = handoff.scheduledInstant.map(day.key) ?? handoff.current.date
                    handoffsByDate[displayedDate, default: []].append(handoff)
                }
            }
        }
        days = (0..<7).map { offset in
            let date = day.calendar.startOfDay(for: day.adding(offset, to: sunday))
            let key = day.key(date)
            let nights = custodyScope.map { child in
                let custody = timeline.monthCustody(on: key, child: child.id, device: deviceCycles[child.id])
                let band = custody.overnightOwner.map { CalendarMonth.Band(leadingOwner: $0, trailingOwner: $0) }
                return CalendarMonth.ChildNight(childID: child.id, name: child.name, custody: custody, band: band)
            }
            var groups: [OwnerGroup] = []
            for night in nights {
                let owner = night.custody.overnightOwner
                if let index = groups.firstIndex(where: { $0.ownerID == owner }) {
                    groups[index].childIDs.append(night.childID)
                    groups[index].names.append(night.name)
                } else {
                    groups.append(OwnerGroup(ownerID: owner, childIDs: [night.childID], names: [night.name]))
                }
            }
            var items = (events[key] ?? []).map(Item.event)
            items += (handoffsByDate[key] ?? []).map(Item.handoff)
            items.sort { $0.order(on: date, day: day) < $1.order(on: date, day: day) }
            return Day(date: date, key: key, nights: nights, owners: groups, items: items)
        }
    }

    func heading(in locale: Locale) -> (dates: String, years: String, accessibilityLabel: String) {
        Self.heading(from: start, through: end, calendar: civil.calendar, locale: locale)
    }

    static func heading(from start: Date, through end: Date, calendar: Calendar, locale: Locale)
        -> (dates: String, years: String, accessibilityLabel: String) {
        let date = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        let interval = Date.IntervalFormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        func compactRange(_ style: Date.IntervalFormatStyle) -> String {
            style.format(start..<end).components(separatedBy: "–")
                .map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "–")
        }

        let dates: String
        if calendar.isDate(start, equalTo: end, toGranularity: .year) {
            dates = compactRange(interval.month(.abbreviated).day())
        } else {
            // A native interval includes both years at rollover. They belong on the separate year line.
            let monthDay = date.month(.abbreviated).day()
            dates = "\(monthDay.format(start))–\(monthDay.format(end))"
        }
        let full = date.weekday(.wide).month(.wide).day().year()
        return (dates, compactRange(interval.year()), "\(full.format(start)) – \(full.format(end))")
    }

    func childLabel(for ids: [String]?) -> String {
        let selected = ids.map(Set.init)
        let names = childScope.filter { selected?.contains($0.id) != false }.map(\.name)
        if names.count == familyChildCount && names.count > 1 {
            return names.count == 2 ? String(localized: "Both children") : String(localized: "All children")
        }
        return names.formatted(.list(type: .and))
    }

    /// Describes this occurrence on the displayed family date, within the active child filter.
    func eventMetadata(_ event: CalendarOccurrence, on date: Date, locale: Locale = .autoupdatingCurrent) -> String {
        let timing = eventTiming(event.value, on: date, locale: locale)
        guard let assigned = event.value.childIDs else { return timing }
        let names = childScope.filter { assigned.contains($0.id) }.map(\.name)
        guard !names.isEmpty, names.count < childScope.count else { return timing }
        let scope = names.formatted(.list(type: .and).locale(locale))
        return String(localized: "\(timing) · \(scope)")
    }

    private func eventTiming(_ value: CalendarEventValue, on date: Date, locale: Locale) -> String {
        guard !value.allDay, let firstDay = civil.date(value.date) else { return String(localized: "All day") }
        let calendar = civil.calendar
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        let start = civil.eventTime(on: firstDay, minute: value.minute)
        let end = value.endingInstant(starting: firstDay, day: civil)
        let lastDay = value.lastDay(starting: firstDay, day: civil)
        let usesDayPeriod = locale.hourCycle == .oneToTwelve || locale.hourCycle == .zeroToEleven
        func clock(_ instant: Date) -> String {
            if usesDayPeriod && calendar.component(.minute, from: instant) == 0 {
                return style.hour().format(instant)
            }
            return style.hour().minute().format(instant)
        }
        guard end > start else { return clock(start) }
        if calendar.isDate(firstDay, inSameDayAs: lastDay) {
            // The clock can repeat an hour during an appointment. Identify its two offsets.
            if calendar.timeZone.secondsFromGMT(for: start) > calendar.timeZone.secondsFromGMT(for: end) {
                let zoned = style.hour().minute().timeZone(.specificName(.short))
                return "\(zoned.format(start))–\(zoned.format(end))"
            }
            // A timed event ending at midnight belongs only to the preceding day.
            guard calendar.isDate(start, inSameDayAs: end) else { return "\(clock(start))–\(clock(end))" }
            let interval = Date.IntervalFormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            var range = interval.hour().minute().format(start..<end)
            if usesDayPeriod {
                // Keep the interval formatter's shared AM/PM and compact whole-hour endpoints.
                let hour = style.hour(.defaultDigits(amPM: .omitted))
                for instant in [start, end] where calendar.component(.minute, from: instant) == 0 {
                    range = range.replacingOccurrences(of: hour.minute().format(instant), with: hour.format(instant))
                }
            }
            return range.components(separatedBy: "–").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "–")
        }

        if calendar.isDate(date, inSameDayAs: lastDay) {
            return String(localized: "Ends \(clock(end))")
        }
        var through = style.weekday(.abbreviated).month(.abbreviated).day()
        if !calendar.isDate(date, equalTo: lastDay, toGranularity: .year) { through = through.year() }
        let lastDate = through.format(lastDay)
        if calendar.isDate(date, inSameDayAs: firstDay) {
            return String(localized: "Starts \(clock(start)) · Through \(lastDate)")
        }
        return String(localized: "Continues through \(lastDate)")
    }
}
