import SwiftUI
import EventKitUI

extension FamilyDay {
    func eventTime(on date: Date, minute: Int) -> Date {
        let start = calendar.startOfDay(for: date)
        if minute == 0 { return start }
        if minute == 1440 {
            return calendar.startOfDay(for: adding(1, to: start))
        }
        // On a midnight offset change the day can begin at 01:00. Include that first
        // instant in the search, so a missing 00:30 stays on its own local date.
        let clock = DateComponents(hour: minute / 60, minute: minute % 60)
        return calendar.nextDate(after: start.addingTimeInterval(-1), matching: clock,
                                 matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward) ?? start
    }

    func eventDateOffset(from start: Date, to end: Date) -> Int {
        // Gregorian day numbers also advance when consecutive local days begin at different hours.
        if let first = calendar.ordinality(of: .day, in: .era, for: start),
           let last = calendar.ordinality(of: .day, in: .era, for: end) {
            return last - first
        }
        return calendar.dateComponents([.day], from: start, to: end).day ?? 0
    }
}

struct CalendarEventValue: Codable, Equatable {
    var title = ""
    var category = "school"
    var date = ""
    var endDate: String? // Inclusive for all-day events. For timed events this is the date of the end clock time.
    var allDay = true
    var minute = 15 * 60
    var endMinute = 16 * 60
    var weekly = false
    /// A missing assignment is an older family-wide event. New events snapshot the selected IDs.
    var childIDs: [String]?
    var location: String?
    var responsibleAdultID: String?
    var responsibleAdultName: String?
    private(set) var responsibleAdultIDs: [String]?

    var assignedAdultIDs: [String] {
        responsibleAdultIDs ?? responsibleAdultID.map { [$0] } ?? []
    }

    mutating func setResponsibleAdults(_ ids: [String], singleName: String? = nil) {
        var seen = Set<String>()
        let selected = ids.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        // Keep zero and single assignments readable by clients with the original event schema.
        responsibleAdultIDs = selected.count > 1 ? selected : nil
        responsibleAdultID = selected.count == 1 ? selected[0] : nil
        responsibleAdultName = responsibleAdultID == nil ? nil : singleName
    }

    init(date: String) { self.date = date }
    init(payload: [String: String]) {
        title = payload["title"] ?? ""
        category = payload["category"] ?? "school"
        date = payload["date"] ?? ""
        allDay = payload["allDay"] != "false"
        endDate = payload["endDate"]
        // Older timed records have a 9–10 AM default shared with calendar export.
        minute = payload["minute"].flatMap(Int.init) ?? (allDay ? minute : 9 * 60)
        endMinute = payload["endMinute"].flatMap(Int.init) ?? (allDay ? endMinute : 10 * 60)
        weekly = payload["repeat"] == "weekly"
        if let encoded = payload["childIDs"] {
            childIDs = (try? JSONDecoder().decode([String].self, from: Data(encoded.utf8))) ?? []
        } else if let child = payload["child"], !child.isEmpty {
            childIDs = [child]
        }
        location = payload["location"]
        responsibleAdultID = payload["responsibleAdultID"]
        responsibleAdultName = payload["responsibleAdultName"]
        if let encoded = payload["responsibleAdultIDs"] {
            responsibleAdultIDs = try? JSONDecoder().decode([String].self, from: Data(encoded.utf8))
        }
    }
    var payload: [String: String] {
        var fields = ["title": title, "category": category, "date": date, "allDay": String(allDay),
                      "minute": String(minute), "endMinute": String(endMinute), "repeat": weekly ? "weekly" : "none"]
        if let endDate, endDate != date { fields["endDate"] = endDate }
        if let childIDs {
            let encoded = try? JSONEncoder().encode(childIDs)
            fields["childIDs"] = encoded.map { String(decoding: $0, as: UTF8.self) } ?? "[]"
            fields["child"] = childIDs.first
        }
        fields["location"] = location
        fields["responsibleAdultID"] = responsibleAdultID
        fields["responsibleAdultName"] = responsibleAdultName
        if let responsibleAdultIDs {
            fields["responsibleAdultIDs"] = try? String(decoding: JSONEncoder().encode(responsibleAdultIDs), as: UTF8.self)
        }
        return fields
    }

    func includes(childID: String) -> Bool { childIDs?.contains(childID) ?? true }

    func includes(anyOf visibleIDs: Set<String>) -> Bool {
        childIDs.map { !visibleIDs.isDisjoint(with: $0) } ?? true
    }

    var isSchoolClosure: Bool { category == "closure" }

    /// Presentation only. The editor, recurrence overrides, and external calendars use the original title.
    var displayTitle: String {
        isSchoolClosure && title.trimmed.isEmpty ? "School break" : title
    }

    func affectedNames(in family: [CustodySetupChild]) -> [String] {
        let assigned = childIDs.map(Set.init)
        return family.compactMap { child in
            guard assigned?.contains(child.id) != false else { return nil }
            return child.pickerName(in: family)
        }
    }

    func hasValidDates(in day: FamilyDay) -> Bool {
        guard let start = day.date(date), let end = day.date(endDate ?? date), end >= start else { return false }
        if allDay { return true }
        guard (0..<1440).contains(minute), (0...1440).contains(endMinute) else { return false }
        return endingInstant(starting: start, day: day) > day.eventTime(on: start, minute: minute)
    }

    func lastDay(starting start: Date, day: FamilyDay) -> Date {
        let end = endDate.flatMap(day.date) ?? start
        if allDay { return max(start, end) }
        let lastInstant = day.eventTime(on: end, minute: endMinute).addingTimeInterval(-1)
        return day.calendar.startOfDay(for: max(start, lastInstant))
    }

    func endingInstant(starting start: Date, day: FamilyDay) -> Date {
        if allDay { return day.adding(1, to: lastDay(starting: start, day: day)) }
        let end = endDate.flatMap(day.date) ?? start
        return day.eventTime(on: end, minute: endMinute)
    }

    func moved(to newStart: Date, day: FamilyDay) -> Self {
        var result = self
        result.date = day.key(newStart)
        if let start = day.date(date), let endDate, let end = day.date(endDate), end > start {
            let duration = day.eventDateOffset(from: start, to: end)
            result.endDate = day.key(day.adding(duration, to: newStart))
        } else {
            result.endDate = nil
        }
        return result
    }
}

enum EventScope: String, CaseIterable { case one = "This event", future = "This and future" }

struct CalendarOccurrence: Identifiable {
    let record: FamilyRecord
    let originalDate: String
    let value: CalendarEventValue
    var id: String { record.id + originalDate }
}

enum EventSchedule {
    struct WeekSpan {
        let occurrence: CalendarOccurrence
        let columns: ClosedRange<Int>
    }

    /// Clip month-grid event bands to each week and place overlapping bands on separate rows.
    static func rangeLanes(in columns: [[CalendarOccurrence]], including: (CalendarEventValue) -> Bool) -> [[WeekSpan]] {
        var spans: [String: WeekSpan] = [:]
        for (column, events) in columns.enumerated() {
            for occurrence in events where including(occurrence.value) {
                let first = spans[occurrence.id]?.columns.lowerBound ?? column
                spans[occurrence.id] = WeekSpan(occurrence: occurrence, columns: first...column)
            }
        }
        let ordered = spans.values.sorted {
            ($0.columns.lowerBound, $0.columns.upperBound, $0.occurrence.id) <
                ($1.columns.lowerBound, $1.columns.upperBound, $1.occurrence.id)
        }
        var lanes: [[WeekSpan]] = []
        for item in ordered {
            if let index = lanes.firstIndex(where: { ($0.last?.columns.upperBound ?? -1) < item.columns.lowerBound }) {
                lanes[index].append(item)
            } else {
                lanes.append([item])
            }
        }
        return lanes
    }

    /// Expand the same recurring occurrences and inclusive civil-date spans for Month and Week.
    static func eventsByDate(in range: ClosedRange<Date>, day: FamilyDay, records: [FamilyRecord],
                             childIDs: Set<String>, filter: String) -> [String: [CalendarOccurrence]] {
        var eventsByDate = [String: [CalendarOccurrence]]()

        for record in records where filter != "Custody" && record.kind == "event" {
            for occurrence in EventSchedule.occurrences(overlapping: range, in: record, day: day) {
                let other = occurrence.value.category == "other"
                guard occurrence.value.includes(anyOf: childIDs),
                      filter == "All" || (filter == "Other" && other) || (filter == "School" && !other),
                      let first = day.date(occurrence.value.date) else { continue }
                let last = min(range.upperBound, occurrence.value.lastDay(starting: first, day: day))
                var visible = max(range.lowerBound, first)
                while visible <= last {
                    eventsByDate[day.key(visible), default: []].append(occurrence)
                    let next = day.adding(1, to: visible)
                    visible = day.calendar.startOfDay(for: next)
                }
            }
        }
        return eventsByDate
    }

    static func occurrences(on date: Date, in record: FamilyRecord, day: FamilyDay) -> [CalendarOccurrence] {
        let civil = day.calendar.startOfDay(for: date)
        return occurrences(overlapping: civil...civil, in: record, day: day)
    }

    static func occurrences(overlapping range: ClosedRange<Date>, in record: FamilyRecord, day: FamilyDay) -> [CalendarOccurrence] {
        let raw = record.payload
        let base = CalendarEventValue(payload: raw)
        let originalAnchor = raw["originalDate"] ?? base.date
        guard record.kind == "event", day.date(originalAnchor) != nil else { return [] }
        let segments = raw.keys.filter { $0.hasPrefix("after.") }.map { String($0.dropFirst(6)) }.sorted()
        var result: [CalendarOccurrence] = []
        for (index, boundary) in ([originalAnchor] + segments).enumerated() {
            let model = index == 0 ? base : raw["after." + boundary].flatMap { decode($0, inheriting: base.childIDs) }
            guard let model, let nominalAnchor = day.date(boundary), let first = day.date(model.date) else { continue }
            // A repeated timed end can occupy its final date in ordinary weeks, yet
            // resolve exactly to the first instant of that date in a transition week.
            let endDate = max(first, model.endDate.flatMap(day.date) ?? first)
            let earliest = max(0, day.eventDateOffset(from: endDate, to: range.lowerBound))
            let latest = day.eventDateOffset(from: first, to: range.upperBound)
            let firstOffset = model.weekly ? ((earliest + 6) / 7) * 7 : earliest
            let lastOffset = model.weekly ? latest : min(0, latest)
            guard firstOffset <= lastOffset else { continue }
            for offset in stride(from: firstOffset, through: lastOffset, by: 7) {
                let nominal = day.key(day.adding(offset, to: nominalAnchor))
                if index < segments.count, nominal >= segments[index] { break }
                guard nominal >= originalAnchor, raw["one." + nominal] == nil else { continue }
                let start = day.adding(offset, to: first)
                let value = model.moved(to: start, day: day)
                if !value.allDay, value.lastDay(starting: start, day: day) < day.calendar.startOfDay(for: range.lowerBound) { continue }
                result.append(CalendarOccurrence(record: record, originalDate: nominal, value: value))
            }
        }
        for (key, text) in raw where key.hasPrefix("one.") {
            let nominal = String(key.dropFirst(4))
            let segment = segments.last { $0 <= nominal }
            let inherited = segment.flatMap { raw["after." + $0] }.flatMap { decode($0)?.childIDs } ?? base.childIDs
            guard let override = decode(text, inheriting: inherited), let first = day.date(override.date),
                  first <= range.upperBound, override.lastDay(starting: first, day: day) >= range.lowerBound else { continue }
            let value = override.moved(to: first, day: day)
            result.append(CalendarOccurrence(record: record, originalDate: nominal, value: value))
        }
        return result
    }
    static func value(forOriginalDate nominal: String, in record: FamilyRecord, day: FamilyDay) -> CalendarEventValue? {
        let p = record.payload
        let base = CalendarEventValue(payload: p)
        let anchor = p["originalDate"] ?? base.date
        let boundary = p.keys.filter { $0.hasPrefix("after.") }.map { String($0.dropFirst(6)) }.filter { $0 <= nominal }.max()
        let segment = boundary.flatMap { p["after." + $0] }.flatMap { decode($0, inheriting: base.childIDs) }
        if let individual = p["one." + nominal] { return decode(individual, inheriting: segment?.childIDs ?? base.childIDs) }
        let value: CalendarEventValue
        if boundary != nil {
            guard let parsed = segment else { return nil }
            value = parsed
        } else { value = base }
        guard let start = day.date(boundary ?? anchor), let original = day.date(nominal), let rendered = day.date(value.date) else { return nil }
        let offset = day.eventDateOffset(from: start, to: original)
        guard offset >= 0, offset == 0 || (value.weekly && offset % 7 == 0) else { return nil }
        return value.moved(to: day.adding(offset, to: rendered), day: day)
    }

    static func decode(_ text: String, inheriting childIDs: [String]? = nil) -> CalendarEventValue? {
        guard var value = try? JSONDecoder().decode(CalendarEventValue.self, from: Data(text.utf8)) else { return nil }
        if value.childIDs == nil { value.childIDs = childIDs }
        return value
    }
    static func changing(_ occurrence: CalendarOccurrence, to value: CalendarEventValue?, scope: EventScope) throws -> FamilyRecord {
        var record = occurrence.record
        let repeating = record.payload["repeat"] == "weekly" || record.payload.keys.contains { $0.hasPrefix("after.") }
        guard repeating else {
            if let value {
                record.payload["originalDate"] = occurrence.originalDate
                for key in ["endDate", "location", "responsibleAdultID", "responsibleAdultName", "responsibleAdultIDs", "childIDs", "child"] {
                    record.payload.removeValue(forKey: key)
                }
                record.payload.merge(value.payload) { _, new in new }
            }
            return record
        }
        let date = occurrence.originalDate
        if scope == .future {
            record.payload = record.payload.filter { key, _ in
                if key.hasPrefix("one.") { return String(key.dropFirst(4)) < date }
                if key.hasPrefix("after.") { return String(key.dropFirst(6)) < date }
                return true
            }
        }
        let key = (scope == .future ? "after." : "one.") + date
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        record.payload[key] = try value.map { String(decoding: try encoder.encode($0), as: UTF8.self) } ?? "deleted"
        return record
    }
}

struct NativeEventEditor: UIViewControllerRepresentable {
    let value: CalendarEventValue
    let day: FamilyDay
    @Environment(\.dismiss) private var dismiss
    final class Coordinator: NSObject, EKEventEditViewDelegate {
        let didFinish: () -> Void
        init(didFinish: @escaping () -> Void) { self.didFinish = didFinish }
        func eventEditViewController(_ controller: EKEventEditViewController, didCompleteWith action: EKEventEditViewAction) { didFinish() }
    }
    func makeCoordinator() -> Coordinator { Coordinator { dismiss() } }
    func makeUIViewController(context: Context) -> EKEventEditViewController {
        let controller = EKEventEditViewController()
        let store = EKEventStore()
        controller.eventStore = store
        let event = EKEvent(eventStore: store)
        event.title = value.title
        event.isAllDay = value.allDay
        let date = day.date(value.date) ?? .now
        event.startDate = value.allDay ? date : day.eventTime(on: date, minute: value.minute)
        event.endDate = value.endingInstant(starting: date, day: day)
        event.timeZone = day.calendar.timeZone
        controller.event = event
        controller.editViewDelegate = context.coordinator
        return controller
    }
    func updateUIViewController(_ controller: EKEventEditViewController, context: Context) {}
}

struct CalendarExportAction: View {
    @Environment(AppStore.self) private var store
    let value: CalendarEventValue
    let key: String
    @State private var shown = false
    private var existing: EKEvent? { CalendarMirror.shared.eventReference(store, key: key) }
    var body: some View {
        Button { shown = true } label: {
            Label(existing == nil ? "Add to device calendar" : "View in device calendar", systemImage: "calendar")
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .sheet(isPresented: $shown) { CalendarExportDestination(value: value, key: key) }
    }
}

struct CalendarExportDestination: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let value: CalendarEventValue
    let key: String

    var body: some View {
        if let existing = CalendarMirror.shared.eventReference(store, key: key) {
            NavigationStack {
                CalendarCopyView(event: existing)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            }
            .modalSheetSurface()
            .modalSheetBackdrop { dismiss() }
        } else {
            NativeEventEditor(value: value, day: FamilyDay(zone: store.familyZone))
        }
    }
}

private struct CalendarCopyView: UIViewControllerRepresentable {
    let event: EKEvent
    func makeUIViewController(context: Context) -> EKEventViewController {
        let view = EKEventViewController()
        view.event = event
        view.allowsEditing = false
        return view
    }
    func updateUIViewController(_ view: EKEventViewController, context: Context) {}
}
