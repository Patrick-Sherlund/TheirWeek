import Foundation

func homeGivenNames(_ givenNames: [String], locale: Locale) -> String {
    if locale.language.languageCode == .english, givenNames.count > 1, let last = givenNames.last {
        return givenNames.dropLast().joined(separator: ", ") + " & " + last
    }
    return givenNames.formatted(.list(type: .and, width: .short).locale(locale))
}

struct HomeWeekStrip: Identifiable {
    let children: [CustodySetupChild]
    let owners: [String?]
    var id: String? { children.first?.id }
}

struct HomeCustodyPickup: Identifiable {
    struct ID: Hashable {
        let recipientID: String
        let date: Date
        let instant: Date?
    }

    let id: ID
    let children: [CustodySetupChild]
    var recipientID: String { id.recipientID }
    var date: Date { id.date }
    var instant: Date? { id.instant }
}

/// A read-only projection of the same authorized records and applied schedules as Calendar.
struct HomeSnapshot {
    let day: FamilyDay
    let children: [CustodySetupChild]
    let parents: [CalendarMonthParent]
    let currentGroups: [CalendarWeek.OwnerGroup]
    let week: CalendarWeek
    let weekStrips: [HomeWeekStrip]
    let previewPickups: [HomeCustodyPickup]
    let nextPickupRefresh: Date
    let laterPickups: [HomeCustodyPickup]
    let requests: [FamilyRecord]
    let eligibleEvents: [CalendarOccurrence]
    var comingUp: ArraySlice<CalendarOccurrence> { eligibleEvents.prefix(3) }
    let activity: [HomeActivity]

    @MainActor init(store: AppStore, now: Date, deviceCycles: [String: CustodyCycle] = [:]) {
        self.init(now: now, zone: store.familyZone, familyID: store.familyID, accountID: store.accountID,
                  parents: CalendarMonthParent.family(in: store), records: store.records, deviceCycles: deviceCycles)
    }

    @MainActor static func deviceCycles(in store: AppStore) throws -> [String: CustodyCycle] {
        guard store.role == "parent" else { return [:] }
        let saved = try store.appliedCalendarSchedules()
        var cycles = [String: CustodyCycle]()
        for child in store.children where !store.hasApprovedCustody(for: child.id) {
            cycles[child.id] = (saved[child.id] ?? saved[""])?.cycle(parent: store.accountID,
                                                                    coParent: store.coParentID ?? "co-parent")
        }
        return cycles
    }

    init(now: Date, zone: TimeZone, familyID: String?, accountID: String, parents: [CalendarMonthParent],
         records snapshot: [FamilyRecord], deviceCycles: [String: CustodyCycle] = [:]) {
        let records = snapshot.filter { $0.familyID == (familyID ?? "") }
        let civil = FamilyDay(zone: zone)
        day = civil
        let roster = records.filter { $0.kind == "child" }.sorted {
            ($0.createdAt, $0.id) < ($1.createdAt, $1.id)
        }.map(CustodySetupChild.init)
        children = roster
        let timeline = CustodyTimeline(records: records, zone: zone)
        self.parents = parents
        // An organizer's saved rotation can still name the co-parent slot after that parent joins.
        let participantIDs = Dictionary(parents.map { ($0.caregiverID, $0.id) }, uniquingKeysWith: { first, _ in first })
        func caregiver(_ id: String) -> String { participantIDs[id] ?? id }
        let calendarWeek = CalendarWeek(containing: now, day: civil, children: roster, familyChildren: roster,
                                        records: records, filter: "Custody", timeline: timeline,
                                        deviceCycles: deviceCycles, includesAgenda: false)
        week = calendarWeek
        let strips = roster.enumerated().map { childIndex, child in
            let owners = calendarWeek.days.map { $0.nights[childIndex].custody.overnightOwner.map(caregiver) }
            return HomeWeekStrip(children: [child], owners: owners)
        }
        if let first = strips.first, strips.dropFirst().allSatisfy({ $0.owners == first.owners }) {
            weekStrips = [HomeWeekStrip(children: roster, owners: first.owners)]
        } else {
            weekStrips = strips
        }
        let ids = roster.map(\.id)
        let firstDay = civil.calendar.startOfDay(for: now)
        let tomorrow = civil.calendar.startOfDay(for: civil.adding(1, to: firstDay))
        func custodyTransfers(on date: Date) -> [ScheduledHandoff] {
            timeline.handoffs(onFamilyDay: date, childIDs: ids, deviceCycles: deviceCycles)
                .filter { !$0.isIndependent }
        }
        let transfers = custodyTransfers(on: now)
        currentGroups = Self.groups(for: roster, now: now, day: civil, timeline: timeline, cycles: deviceCycles,
                                    transfers: transfers, caregiver: caregiver)
        let names = Dictionary(parents.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let duration: TimeInterval = 24 * 60 * 60
        let window = now...now.addingTimeInterval(duration)
        // Midnight rebuilds the snapshot. Include the dates of every pickup that
        // could enter the elapsed-time window before that refresh, even across DST.
        let scanThrough = tomorrow.addingTimeInterval(duration)
        var pickupCandidates = transfers
        var date = tomorrow
        while date < scanThrough {
            pickupCandidates += custodyTransfers(on: date)
            guard let next = civil.calendar.dateInterval(of: .day, for: date)?.end, next > date else { break }
            date = next
        }
        let inWindow = pickupCandidates.filter { $0.scheduledInstant.map(window.contains) == true }
        let preview = Self.groupedPickups(inWindow, children: roster, day: civil, caregiver: caregiver, names: names)
        previewPickups = preview
        nextPickupRefresh = pickupCandidates.compactMap(\.scheduledInstant).reduce(tomorrow) { next, pickup in
            guard pickup >= now else { return next }
            if pickup > window.upperBound { return min(next, pickup.addingTimeInterval(-duration)) }
            if pickup > now { return min(next, pickup) } // Current custody changes at the pickup.
            // Both window endpoints are inclusive. The pickup leaves just after its instant.
            return min(next, Date(timeIntervalSinceReferenceDate: pickup.timeIntervalSinceReferenceDate.nextUp))
        }
        let later = ids.flatMap { id in
            timeline.nextHandoffs(after: nil, childIDs: [id], including: [id], now: firstDay, deviceCycles: deviceCycles) {
                guard !$0.isIndependent, let date = $0.scheduledInstant ?? civil.date($0.current.date) else { return false }
                return date >= tomorrow
            }
        }
        let untimedToday = transfers.filter { $0.scheduledInstant == nil }
        let previewIDs = Set(preview.map(\.id))
        laterPickups = Self.groupedPickups(untimedToday + later, children: roster, day: civil, caregiver: caregiver, names: names)
            .filter { !previewIDs.contains($0.id) }

        let pending = ScheduleRequestScope.sortedPending(in: records, accountID: accountID, parents: parents, day: civil)
        let initial = InitialRotationReview.groups(in: records, familyID: familyID ?? "").filter { !$0.isApproved }
        let groupedRequests = initial.compactMap { review in records.first { $0.id == review.recordIDs.first } }
        let candidates = (groupedRequests + pending).map { record in
            (record, ScheduleRequestScope.direction(for: record, accountID: accountID, parents: parents))
        }
        requests = candidates.filter { $0.1.isIncoming }.map(\.0) + candidates.compactMap { record, direction in
            if case .outgoing = direction { return record }
            return nil
        }
        let childIDs = Set(ids)
        eligibleEvents = Self.eligibleEvents(in: records, now: now, day: civil, childIDs: childIDs)
        activity = Self.activity(in: records, now: now, day: civil, childIDs: childIDs)
    }

    private static func groups(for children: [CustodySetupChild], now: Date, day: FamilyDay,
                               timeline: CustodyTimeline, cycles: [String: CustodyCycle], transfers: [ScheduledHandoff],
                               caregiver: (String) -> String) -> [CalendarWeek.OwnerGroup] {
        var groups = [CalendarWeek.OwnerGroup]()
        for child in children {
            let device = cycles[child.id]
            let familyKey = day.key(now)
            let familyNight = timeline.monthCustody(on: familyKey, child: child.id, device: device)
            let local = FamilyDay(zone: familyNight.scheduleTimeZone ?? day.calendar.timeZone)
            let key = local.key(now)
            let night = key == familyKey ? familyNight : timeline.monthCustody(on: key, child: child.id, device: device)
            let transfer = timeline.custodyTransfer(on: key, child: child.id, to: night.overnightOwner, device: device)
            // A custody transfer has priority over an independent appointment on the same day.
            let time = transfer.map(\.scheduledInstant) ?? (night.initialPickup ?? (night.incoming == nil ? nil : night.handoff))
            let owner: String?
            let childTransfers = transfers.filter { $0.childIDs.contains(child.id) }
            if let arrived = childTransfers.last(where: { $0.scheduledInstant.map { $0 <= now } ?? false }) {
                owner = arrived.recipientID
            } else if let departing = childTransfers.first(where: { $0.scheduledInstant.map { $0 > now } ?? false }) {
                owner = departing.sourceID
            } else if let time, now < time {
                let priorKey = local.key(local.adding(-1, to: now))
                owner = timeline.monthCustody(on: priorKey, child: child.id, device: device).overnightOwner
            } else {
                owner = night.overnightOwner
            }
            let ownerID = owner.map(caregiver)
            if let index = groups.firstIndex(where: { $0.ownerID == ownerID }) {
                groups[index].childIDs.append(child.id)
                groups[index].names.append(child.firstName)
            } else {
                groups.append(.init(ownerID: ownerID, childIDs: [child.id], names: [child.firstName]))
            }
        }
        return groups
    }

    private static func groupedPickups(_ transfers: [ScheduledHandoff], children: [CustodySetupChild],
                                       day: FamilyDay, caregiver: (String) -> String,
                                       names: [String: String]) -> [HomeCustodyPickup] {
        var groups = [HomeCustodyPickup.ID: Set<String>]()
        for transfer in transfers {
            let instant = transfer.scheduledInstant
            guard let date = instant ?? day.date(transfer.current.date) else { continue }
            let id = HomeCustodyPickup.ID(recipientID: caregiver(transfer.recipientID),
                                          date: day.calendar.startOfDay(for: date), instant: instant)
            groups[id, default: []].formUnion(transfer.childIDs)
        }
        return groups.map { key, childIDs in
            HomeCustodyPickup(id: key, children: children.filter { childIDs.contains($0.id) })
        }.sorted {
            ($0.date, $0.instant ?? .distantFuture, names[$0.recipientID] ?? "", $0.recipientID)
                < ($1.date, $1.instant ?? .distantFuture, names[$1.recipientID] ?? "", $1.recipientID)
        }
    }

    static func activity(in records: [FamilyRecord], now: Date, day: FamilyDay, childIDs: Set<String>) -> [HomeActivity] {
        let decisions = ScheduleRequestHistory.months(in: records, filters: ScheduleHistoryFilters(), day: day)
            .flatMap(\.days).flatMap(\.records).compactMap { record in
                record.resolvedAt.map { HomeActivity.decision(record, $0) }
            }
        let additions = records.compactMap { record -> HomeActivity? in
            guard record.kind == "event" else { return nil }
            let nominal = record.payload["originalDate"] ?? record.payload["date"] ?? ""
            guard let start = day.date(nominal) else { return nil }
            // An edited occurrence opens its current terms. If the series' very first
            // occurrence was removed, open the nearest surviving occurrence instead.
            if let value = EventSchedule.value(forOriginalDate: nominal, in: record, day: day),
               value.hasValidDates(in: day), value.includes(anyOf: childIDs) {
                return .event(CalendarOccurrence(record: record, originalDate: nominal, value: value), record.createdAt)
            }
            return Self.nextOccurrence(in: record, after: min(start, now), day: day, childIDs: childIDs)
                .map { .event($0, record.createdAt) }
        }
        return (decisions + additions).sorted { ($0.date, $0.id) > ($1.date, $1.id) }
    }

    /// The Home preview and full Events list use the same seven family-local calendar dates.
    static func eligibleEvents(in records: [FamilyRecord], now: Date, day: FamilyDay, childIDs: Set<String>) -> [CalendarOccurrence] {
        let first = day.calendar.startOfDay(for: now)
        let last = day.calendar.startOfDay(for: day.adding(6, to: first))
        return records.filter { $0.kind == "event" }.flatMap { record in
            remainingOccurrences(in: record, overlapping: first...last, after: now, day: day, childIDs: childIDs)
        }.sorted { eventOrder($0, day: day) < eventOrder($1, day: day) }
    }

    private static func eventOrder(_ event: CalendarOccurrence, day: FamilyDay) -> (Date, String, String) {
        let value = event.value
        let date = day.date(value.date) ?? .distantFuture
        return (value.allDay ? date : day.eventTime(on: date, minute: value.minute), value.displayTitle, event.id)
    }

    private static func remainingOccurrences(in record: FamilyRecord, overlapping range: ClosedRange<Date>,
                                             after now: Date, day: FamilyDay, childIDs: Set<String>) -> [CalendarOccurrence] {
        EventSchedule.occurrences(overlapping: range, in: record, day: day).filter { occurrence in
            let value = occurrence.value
            guard value.includes(anyOf: childIDs), value.hasValidDates(in: day),
                  let start = day.date(value.date), start <= range.upperBound else { return false }
            if value.allDay {
                return value.lastDay(starting: start, day: day) >= day.calendar.startOfDay(for: now)
            }
            return value.endingInstant(starting: start, day: day) > now
        }
    }

    /// The next actual occurrence of each calendar entry. Include moved occurrences
    /// and future series segments without expanding years of unrelated weekly dates.
    private static func nextOccurrence(in record: FamilyRecord, after now: Date, day: FamilyDay,
                                       childIDs: Set<String>) -> CalendarOccurrence? {
        let start = day.calendar.startOfDay(for: now)
        let base = CalendarEventValue(payload: record.payload)
        let edits = record.payload.filter { $0.key.hasPrefix("one.") || $0.key.hasPrefix("after.") }
        var starts: Set<Date> = [start]
        for value in [base] + edits.compactMap({ EventSchedule.decode($0.value) }) {
            if let date = day.date(value.date), date > start { starts.insert(date) }
        }
        // The next week's occurrence can have been removed or rescheduled; at
        // most one additional week per individual edit must be checked.
        let span = 7 * (1 + edits.keys.filter { $0.hasPrefix("one.") }.count)
        for window in starts.sorted() {
            let range = window...day.adding(span, to: window)
            let eligible = remainingOccurrences(in: record, overlapping: range, after: now, day: day, childIDs: childIDs)
            if let first = eligible.min(by: { eventOrder($0, day: day) < eventOrder($1, day: day) }) { return first }
        }
        return nil
    }
}

/// Display the occurrence's effective dates, including changes to one date in a repeating series.
struct HomeEventSummary {
    let title: String
    let audience: String?
    let timing: String
    let timingDetail: String?

    init(occurrence: CalendarOccurrence, children: [CustodySetupChild], day: FamilyDay, now: Date, locale: Locale) {
        let value = occurrence.value
        title = value.displayTitle
        if let ids = value.childIDs {
            let selected = Set(ids)
            let names = children.filter { selected.contains($0.id) }.map(\.firstName)
            audience = names.isEmpty ? nil : String(localized: "For \(homeGivenNames(names, locale: locale))", locale: locale)
        } else {
            // Calendar treats pre-assignment records as family-wide.
            audience = children.isEmpty ? nil : String(localized: "For all children", locale: locale)
        }

        guard let date = day.date(value.date) else {
            timing = ""
            timingDetail = nil
            return
        }
        let style = Date.FormatStyle(locale: locale, calendar: day.calendar, timeZone: day.calendar.timeZone)
        let start = value.allDay ? date : day.eventTime(on: date, minute: value.minute)
        let endingInstant = value.endingInstant(starting: date, day: day)
        if start <= now && now < endingInstant {
            timing = String(localized: "Ongoing", locale: locale)
            let end = value.allDay ? value.lastDay(starting: date, day: day) : endingInstant
            let endDate = style.month(.abbreviated).day().format(end)
            timingDetail = String(localized: "Ends \(endDate)", locale: locale)
        } else {
            timing = style.weekday(.abbreviated).month(.abbreviated).day().format(start)
            if value.allDay {
                timingDetail = String(localized: "All day", locale: locale)
            } else {
                let usesDayPeriod = locale.hourCycle == .oneToTwelve || locale.hourCycle == .zeroToEleven
                let wholeHour = day.calendar.component(.minute, from: start) == 0
                let clock = usesDayPeriod && wholeHour ? style.hour() : style.hour().minute()
                timingDetail = clock.timeZone(.specificName(.short)).format(start)
            }
        }
    }
}

/// A Home row describes the saved offer in requester order from either account.
struct HomeNightSwap: Identifiable {
    struct Side {
        let parent: CalendarMonthParent
        let ranges: [String]
        let nightCount: Int
        var datesLabel: String { ranges.joined(separator: ", ") }

        init(parent: CalendarMonthParent, nights: [SwapReviewPlan.Night], day: FamilyDay,
             includesYears: Bool, locale: Locale) {
            self.parent = parent
            let dates = nights.filter { $0.proposed?.id == parent.id }.map(\.date)
            nightCount = dates.count
            let runs = SwapReviewDateLayout.runs(from: dates, day: day)
            ranges = runs.enumerated().map { index, run in
                let start = run.id, end = run.end
                let sameMonthAsPrevious = index > 0 && day.calendar.isDate(runs[index - 1].end, equalTo: start, toGranularity: .month)
                guard sameMonthAsPrevious else {
                    return day.swapDateRange(from: start, through: end, includingYear: includesYears, locale: locale)
                }
                // The preceding range already supplied this month. Keep a new
                // endpoint month (and year when required) visible even after wrapping.
                func numeral(_ date: Date) -> String { day.format(date, style: .dateTime.day().locale(locale)) }
                func withYear(_ label: String, at date: Date) -> String {
                    let year = day.format(date, style: .dateTime.year().locale(locale))
                    return String(localized: "\(label), \(year)", locale: locale)
                }
                if day.calendar.isDate(start, equalTo: end, toGranularity: .month) {
                    let numbers = start == end ? numeral(start) : numeral(start) + "–" + numeral(end)
                    return includesYears ? withYear(numbers, at: end) : numbers
                }
                let crossesYear = !day.calendar.isDate(start, equalTo: end, toGranularity: .year)
                let first = crossesYear ? withYear(numeral(start), at: start) : numeral(start)
                return first + "–" + day.swapDateRange(from: end, through: end, includingYear: includesYears, locale: locale)
            }
        }
    }

    let id: String
    let childrenLabel: String
    let yearSubtitle: String?
    let requester: Side
    let reviewer: Side

    init?(record: FamilyRecord, parents: [CalendarMonthParent], children: [CustodySetupChild],
          day: FamilyDay, now: Date, locale: Locale) {
        let senderID = ScheduleRequestScope.senderID(for: record)
        let recipientID = ScheduleRequestScope.recipientID(for: record, parents: parents)
        guard record.kind == "proposal", record.payload["type"] == "swap", record.payload["status"] == "pending",
              let sender = parents.first(where: { $0.id == senderID }),
              let recipient = parents.first(where: { $0.id == recipientID }), sender.id != recipient.id else { return nil }

        let (names, ordered) = ScheduleRequestScope.givenNames(for: record, roster: children)
        guard !ordered.isEmpty,
              let plan = SwapReviewPlan(submitted: record, day: day, parents: parents, childNames: names, deduplicateForDisplay: true),
              let first = plan.nights.first?.date, let last = plan.nights.last?.date else { return nil }

        id = record.id
        childrenLabel = homeGivenNames(ordered, locale: locale)
        let crossesYear = !day.calendar.isDate(first, equalTo: last, toGranularity: .year)
        if !crossesYear && !day.calendar.isDate(first, equalTo: now, toGranularity: .year) {
            var style = Date.IntervalFormatStyle().month(.abbreviated).year().locale(locale)
            style.timeZone = day.calendar.timeZone
            style.calendar = day.calendar
            yearSubtitle = style.format(first..<last).components(separatedBy: "–")
                .map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "–")
        } else {
            yearSubtitle = nil
        }
        requester = Side(parent: sender, nights: plan.nights, day: day, includesYears: crossesYear, locale: locale)
        reviewer = Side(parent: recipient, nights: plan.nights, day: day, includesYears: crossesYear, locale: locale)
        guard requester.nightCount > 0, reviewer.nightCount > 0 else { return nil }
    }
}

enum HomeActivity: Identifiable {
    case event(CalendarOccurrence, Date)
    case decision(FamilyRecord, Date)

    var date: Date {
        switch self {
        case .event(_, let date), .decision(_, let date): date
        }
    }

    var id: String {
        switch self {
        case .event(let occurrence, _): "added:" + occurrence.record.id
        case .decision(let record, _): "decided:" + (record.initialRotationReviewID ?? record.id)
        }
    }
}
