import SwiftUI
import EventKit
import CryptoKit

private struct MirrorItem: Codable {
    var marker: String
    var day: String
    var localID: String?
    var externalID: String?
    var pendingDeletion: Bool?
}

private struct MirrorConnection: Codable {
    var installation = UUID().uuidString
    var transport: String
    var calendarID: String?
    var title: String
    var items = [String: MirrorItem]()
    var updated: Date?
}

@MainActor
final class CalendarMirror {
    static let shared = CalendarMirror()
    private let events = EKEventStore()
    private(set) var busy = false

    private func file(_ store: AppStore) -> URL {
        CalendarDraftVault.url(for: store.calendarDraftScope, prefix: "mirror-")
    }
    private func load(_ store: AppStore) throws -> MirrorConnection? {
        let location = file(store)
        guard FileManager.default.fileExists(atPath: location.path) else { return nil }
        return try JSONDecoder().decode(MirrorConnection.self, from: Data(contentsOf: location))
    }
    private func save(_ connection: MirrorConnection, _ store: AppStore) throws {
        var folder = file(store).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        try JSONEncoder().encode(connection).write(to: file(store), options: [.atomic, .completeFileProtection])
    }
    func summary(_ store: AppStore) -> (String, Date?)? {
        guard let connection = try? load(store) else { return nil }
        return (connection.title, connection.updated)
    }
    func hasNativeGoogle(_ store: AppStore) -> Bool { (try? load(store))?.transport == "google-eventkit" }
    func eligible() async throws -> [EKCalendar] {
        guard try await events.requestFullAccessToEvents() else {
            throw WeekError("To keep a calendar updated, allow Full Access in iPhone Settings. Individual events can still be saved.")
        }
        return events.calendars(for: .event).filter {
            $0.allowsContentModifications && !$0.isSubscribed && $0.source.sourceType == .calDAV
        }.sorted { ($0.source.title, $0.title) < ($1.source.title, $1.title) }
    }
    private func lease(_ connection: MirrorConnection, store: AppStore) async throws {
        guard let family = store.familyID, store.role == "parent", store.online else {
            throw WeekError("Connect to the family to update this calendar.")
        }
        let account = store.accountID
        let response = try await store.rpc("claim_calendar_writer", ["p_family_id":family,
                                 "p_installation":connection.installation, "p_transport":connection.transport])
        guard store.accountID == account, store.familyID == family, store.role == "parent", store.online else { throw CancellationError() }
        guard try JSONDecoder().decode(Bool.self, from: response) else {
            throw WeekError("Another iPhone is updating this calendar. Disconnect it before switching phones.")
        }
    }
    func connect(_ store: AppStore, existing: EKCalendar?) async throws {
        guard !busy else { throw WeekError("An update is already in progress.") }
        busy = true
        defer { busy = false }
        let previous = try load(store)
        if previous?.calendarID != nil { throw WeekError("Disconnect the current calendar first.") }
        let transport = existing.map { $0.source.title.lowercased().contains("icloud") ? "icloud" : "google-eventkit" } ?? "icloud"
        if previous != nil && existing == nil { throw WeekError("Choose the calendar created during the earlier attempt to finish connecting.") }
        let calendars = try await eligible()
        guard let source = existing?.source ?? calendars.first(where: { $0.source.title.caseInsensitiveCompare("iCloud") == .orderedSame })?.source else {
            throw WeekError("Choose an existing dedicated calendar, or enable iCloud Calendar in iPhone Settings.")
        }
        var connection = previous ?? MirrorConnection(transport: transport, title: existing?.title ?? "TheirWeek")
        connection.transport = transport
        try await lease(connection, store: store)
        let calendar: EKCalendar
        if let existing { calendar = existing }
        else {
            if calendars.contains(where: { $0.source.sourceIdentifier == source.sourceIdentifier && $0.title == "TheirWeek" }) {
                throw WeekError("A TheirWeek calendar already exists. Choose it from the existing calendars.")
            }
            try save(connection, store)
            calendar = EKCalendar(for: .event, eventStore: events)
            calendar.title = "TheirWeek"
            calendar.source = source
            try events.saveCalendar(calendar, commit: true)
        }
        connection.calendarID = calendar.calendarIdentifier
        connection.title = calendar.title
        try save(connection, store)
    }

    func desired(_ store: AppStore, day: FamilyDay, date: Date, timeline: CustodyTimeline, eventRecords: [FamilyRecord]) -> [String: CalendarEventValue] {
        var values: [String: CalendarEventValue] = [:]
        let key = day.key(date)
        for child in store.children {
            let custodyKey = "custody/" + child.id + "/" + key
            guard timeline.hasHandoffEdit(on: key, child: child.id) else {
                if let value = custodyEvent(store, day: day, date: date, child: child, timeline: timeline) {
                    values[custodyKey] = value
                }
                continue
            }

            let owner = timeline.monthCustody(on: key, child: child.id).overnightOwner
            let overnight = child.eventChildName + (owner.map { " with " + store.custodyName($0) } ?? "")
            let anchored = timeline.handoffs(anchoredOn: key, child: child.id)
            let primary = anchored.first(where: \.isIndependent) ?? anchored.first
            for transfer in anchored {
                guard let ref = transfer.references[child.id] else { continue }
                let identity = transfer == primary ? custodyKey : "handoff/" + child.id + "/" + key + "/" + ref
                var entry = CalendarEventValue(date: transfer.current.date)
                let arrivalOwner = timeline.agreedOwner(on: transfer.current.date, child: child.id)
                let arrivalNight = child.eventChildName +
                    (arrivalOwner.map { " with " + store.custodyName($0) } ?? "")
                entry.title = (transfer.direction == .pickup ? "Pickup by " : "Drop-off by ") +
                    store.custodyName(transfer.current.actorID) + " · " + arrivalNight
                if let minute = transfer.current.minute {
                    let civil = FamilyDay(zone: transfer.zone)
                    guard let date = civil.date(transfer.current.date) else { continue }
                    let instant = civil.time(on: date, minute: minute)
                    let clock = day.calendar.dateComponents([.hour, .minute], from: instant)
                    entry.allDay = false
                    entry.date = day.key(instant)
                    entry.minute = (clock.hour ?? 0) * 60 + (clock.minute ?? 0)
                    entry.endMinute = min(entry.minute + 1, 1440)
                }
                values[identity] = entry
            }
            if owner != nil, primary?.current.date != key {
                var summary = CalendarEventValue(date: key)
                summary.title = overnight
                values[primary == nil ? custodyKey : "overnight/" + child.id + "/" + key] = summary
            }
        }
        for record in eventRecords {
            for entry in EventSchedule.occurrences(on: date, in: record, day: day) { values["event/" + entry.id] = entry.value }
        }
        return values
    }

    func custodyEvent(_ store: AppStore, day: FamilyDay, date: Date, child: FamilyRecord, timeline: CustodyTimeline? = nil) -> CalendarEventValue? {
        let custody = (timeline ?? CustodyTimeline(records: store.records, zone: store.familyZone)).custody(on: date, child: child.id)
        guard custody.overnightOwner != nil || custody.agreedPickup != nil else { return nil }
        var event = CalendarEventValue(date: day.key(date))
        let childName = child.eventChildName
        event.title = childName + (custody.overnightOwner.map { " with " + store.custodyName($0) } ?? "")
        if let pickup = custody.pickup {
            let time = pickup.time
            if custody.agreedPickup != nil {
                event.title = "Pickup by " + store.custodyName(pickup.parentID) + " · " + event.title
                event.location = pickup.location
            } else {
                event.title = (custody.initialPickup == nil ? "Handoff · " : "Pickup · ") + event.title
            }
            event.allDay = false
            event.minute = day.calendar.component(.hour, from: time) * 60 + day.calendar.component(.minute, from: time)
            event.endMinute = min(event.minute + 1, 1440)
        }
        return event
    }

    func eventReference(_ store: AppStore, key: String) -> EKEvent? {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess,
              let connection = try? load(store), let item = connection.items[key],
              let id = item.localID, let event = events.calendarItem(withIdentifier: id) as? EKEvent,
              event.calendar.calendarIdentifier == connection.calendarID, event.notes == item.marker else { return nil }
        return event
    }

    func sync(_ store: AppStore) async throws {
        guard !busy, var c = try load(store), let calendarID = c.calendarID else { return }
        busy = true
        defer { busy = false }
        let scope = store.calendarDraftScope
        try await lease(c, store: store)
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess,
              let calendar = events.calendar(withIdentifier: calendarID), calendar.allowsContentModifications else {
            throw WeekError("The destination is unavailable. Check Calendar access or reconnect the dedicated calendar.")
        }
        let day = FamilyDay(zone: store.familyZone)
        let now = day.calendar.startOfDay(for: .now)
        var dates = Set((0..<366).map { day.key(day.adding($0, to: now)) } + c.items.values.map(\.day))
        let window = day.key(now)...day.key(day.adding(365, to: now))
        for record in store.records where record.kind == "proposal" && record.payload["status"] == "approved" {
            if let plan = OvernightPlan(stored: record) {
                for change in plan.handoffChanges {
                    guard let term = change.proposed ?? change.current else { continue }
                    if window.contains(term.date) || c.items["custody/" + change.childID + "/" + term.anchor] != nil ||
                        c.items["handoff/" + change.childID + "/" + term.anchor + "/" + term.reference] != nil {
                        dates.insert(term.anchor)
                    }
                }
                continue
            }
            guard record.payload["type"] == "handoff", let anchor = record.payload["occurrenceDate"], let destination = record.payload["start"],
                  let references = ScheduledHandoff.references(in: record) else { continue }
            if window.contains(destination) || references.contains(where: { child, ref in
                c.items["custody/" + child + "/" + anchor] != nil || c.items["handoff/" + child + "/" + anchor + "/" + ref] != nil
            }) { dates.insert(anchor) }
        }
        let timeline = CustodyTimeline(records: store.records, zone: store.familyZone)
        let eventRecords = store.records.filter { $0.kind == "event" }
        var planned = [String: CalendarEventValue]()
        for key in dates { if let date = day.date(key) { planned.merge(desired(store, day: day, date: date, timeline: timeline, eventRecords: eventRecords)) { _, new in new } } }
        let eventIndex = Dictionary(grouping: eventRecords, by: \.id)
        for key in c.items.keys where key.hasPrefix("event/") && planned[key] == nil {
            let identity = key.dropFirst("event/".count)
            guard identity.count > 10, let record = eventIndex[String(identity.dropLast(10))]?.first else { continue }
            planned[key] = EventSchedule.value(forOriginalDate: String(identity.suffix(10)), in: record, day: day)
        }
        var markers = [String: [EKEvent]]()
        // Include old exported dates after rescheduling and break ranges into provider-safe windows.
        let ranges = Set((Array(dates) + planned.values.map(\.date)).map { String($0.prefix(7)) })
        for month in ranges {
            guard let first = day.date(month + "-01"), let end = day.calendar.date(byAdding: .month, value: 1, to: first) else { continue }
            for event in events.events(matching: events.predicateForEvents(withStart: first, end: end, calendars: [calendar])) {
                if let marker = event.notes, marker.hasPrefix("TheirWeek mirror ") { markers[marker, default: []].append(event) }
            }
        }
        var renewed = Date.now
        var unresolved = 0
        for key in Set(c.items.keys).union(planned.keys).sorted() {
            try Task.checkCancellation()
            guard store.calendarDraftScope == scope, store.role == "parent", store.online else { throw CancellationError() }
            if Date.now.timeIntervalSince(renewed) > 30 {
                try await lease(c, store: store)
                renewed = .now
            }
            let value = planned[key]
            let prior = c.items[key]
            let markerData = Data((scope + "|" + c.transport + "|" + key).utf8)
            let marker = "TheirWeek mirror " + SHA256.hash(data: markerData).map { String(format: "%02x", $0) }.joined()
            var matches = markers[marker] ?? []
            if let id = prior?.localID, let found = events.calendarItem(withIdentifier: id) as? EKEvent,
               found.calendar.calendarIdentifier == calendarID, found.notes == marker { matches.append(found) }
            if matches.isEmpty, let id = prior?.externalID {
                matches = events.calendarItems(withExternalIdentifier: id).compactMap { $0 as? EKEvent }.filter {
                    $0.calendar.calendarIdentifier == calendarID && $0.notes == marker
                }
            }
            let unique = Dictionary(grouping: matches, by: \.calendarItemIdentifier).compactMap { $0.value.first }
            if unique.isEmpty, value == nil, prior?.pendingDeletion == true {
                c.items.removeValue(forKey: key)
                continue
            }
            guard unique.count < 2, !(unique.isEmpty && prior != nil) else {
                unresolved += 1
                continue
            }
            if let value, let date = day.date(value.date) {
                var mapping = prior ?? MirrorItem(marker: marker, day: value.date)
                let event = unique.first ?? EKEvent(eventStore: events)
                let start = value.allDay ? date : day.eventTime(on: date, minute: value.minute)
                let end = value.endingInstant(starting: date, day: day)
                if unique.isEmpty || event.title != value.title || event.startDate != start || event.endDate != end || event.isAllDay != value.allDay {
                    if prior == nil {
                        c.items[key] = mapping
                        try save(c, store)
                    }
                    event.calendar = calendar
                    event.title = value.title
                    event.notes = marker
                    event.timeZone = store.familyZone
                    event.isAllDay = value.allDay
                    event.startDate = start
                    event.endDate = end
                    try events.save(event, span: .thisEvent, commit: true)
                }
                mapping.pendingDeletion = nil
                mapping.day = value.date
                mapping.localID = event.calendarItemIdentifier
                mapping.externalID = event.calendarItemExternalIdentifier
                c.items[key] = mapping
            } else if let event = unique.first {
                c.items[key]?.pendingDeletion = true
                try save(c, store)
                try events.remove(event, span: .thisEvent, commit: true)
                c.items.removeValue(forKey: key)
            }
            await Task.yield()
        }
        if unresolved == 0 { c.updated = .now }
        try save(c, store)
        if unresolved > 0 {
            throw WeekError("Could not identify \(unresolved) mirrored event(s). Other events were updated. Check the destination before reconnecting.")
        }
    }

    func disconnect(_ store: AppStore, cleanup: Bool) async throws {
        guard !busy, var c = try load(store) else { return }
        busy = true
        defer { busy = false }
        if cleanup {
            try await lease(c, store: store)
            guard let calendarID = c.calendarID, EKEventStore.authorizationStatus(for: .event) == .fullAccess else { throw WeekError("Calendar access is required to remove mirrored events.") }
            var unresolved = 0
            var renewed = Date.now
            let scope = store.calendarDraftScope
            for (key, item) in c.items {
                guard scope == store.calendarDraftScope, store.role == "parent", store.online else { throw CancellationError() }
                if Date.now.timeIntervalSince(renewed) > 30 { try await lease(c, store: store); renewed = .now }
                let direct = item.localID.flatMap { events.calendarItem(withIdentifier: $0) as? EKEvent }
                let alternatives = item.externalID.map { events.calendarItems(withExternalIdentifier: $0).compactMap { $0 as? EKEvent } } ?? []
                let owned = ([direct].compactMap { $0 } + alternatives).filter { $0.calendar.calendarIdentifier == calendarID && $0.notes == item.marker }
                let ids = Set(owned.map(\.calendarItemIdentifier))
                if ids.isEmpty, item.pendingDeletion == true {
                    c.items.removeValue(forKey: key)
                } else if ids.count == 1, let event = owned.first {
                    c.items[key]?.pendingDeletion = true
                    try save(c, store)
                    try events.remove(event, span: .thisEvent, commit: true)
                    c.items.removeValue(forKey: key)
                } else { unresolved += 1 }
                try save(c, store)
                await Task.yield()
            }
            if unresolved > 0 { throw WeekError("Some copies could not be identified. Remove them in Calendar, then disconnect and keep copies.") }
        }
        if let family = store.familyID, store.online {
            _ = try await store.rpc("release_calendar_writer", ["p_family_id":family, "p_installation":c.installation, "p_transport":c.transport])
        }
        try FileManager.default.removeItem(at: file(store))
    }
}

struct CalendarSyncScreen: View {
    @Environment(AppStore.self) private var store
    @State private var summary: (String, Date?)?
    @State private var googleInUse = false
    @State private var choices: [EKCalendar] = []
    @State private var choosing = false
    @State private var disconnecting = false
    @State private var working = false
    @State private var errorText: String?
    private let mirror = CalendarMirror.shared
    var body: some View {
        Form {
            if let summary {
                LabeledContent("Destination", value: summary.0)
                if let update = summary.1 { LabeledContent("Updated on this iPhone", value: update.formatted(date: .abbreviated, time: .shortened)) }
                Button("Sync now") { run { try await mirror.sync(store) } }
                    .buttonStyle(PrimaryAction(.compact))
                Button("Disconnect", role: .destructive) { disconnecting = true }
            } else {
                Section {
                    Button("Connect iCloud Calendar") { run { try await mirror.connect(store, existing: nil); try await mirror.sync(store) } }
                        .buttonStyle(PrimaryAction(.compact))
                    Button("Choose a calendar on this iPhone") { run { choices = try await mirror.eligible().filter { !googleInUse || $0.source.title.localizedCaseInsensitiveContains("iCloud") }; choosing = true } }
                } footer: {
                    Text("Approved events will appear in a dedicated calendar. Anyone with access to that calendar can read them.")
                }
            }
            if GoogleCalendarSetup.configured, store.backend != nil, store.familyID != nil {
                GoogleCalendarControls(hasNativeGoogle: mirror.hasNativeGoogle(store)) { googleInUse = $0 }
            }
            if !store.online { Text("Sign in and connect to the family to enable automatic updates.") }
            if let errorText { Text(errorText).foregroundStyle(.primary) }
        }
        .navigationTitle("Calendar sync")
        .disabled(working)
        .onAppear { summary = mirror.summary(store) }
        .sheet(isPresented: $choosing) {
            NavigationStack {
                List {
                    Section {
                        ForEach(choices, id: \.calendarIdentifier) { c in
                            Button(c.title + " · " + c.source.title) {
                                choosing = false
                                run { try await mirror.connect(store, existing: c); try await mirror.sync(store) }
                            }
                        }
                        Text("For Google, open Settings → Apps → Calendar → Calendar Accounts and enable Calendars for the selected Google account.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    .listRowBackground(ModalSheetColors.card)
                }
                .scrollContentBackground(.hidden)
                .modalSheetPage()
                .navigationTitle("Choose a dedicated calendar").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { choosing = false } } }
            }
            .modalSheetSurface()
            .modalSheetBackdrop { choosing = false }
        }
        .confirmationDialog("Disconnect calendar?", isPresented: $disconnecting, titleVisibility: .visible) {
            Button("Disconnect and keep copies") { run { try await mirror.disconnect(store, cleanup: false) } }
            Button("Disconnect and remove copies", role: .destructive) { run { try await mirror.disconnect(store, cleanup: true) } }
        }
    }
    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        guard !working, store.online, store.familyID != nil, store.role == "parent" else {
            errorText = "Sign in and connect to the family first."; return
        }
        working = true
        errorText = nil
        Task {
            do { try await work() } catch { errorText = error.localizedDescription }
            summary = mirror.summary(store)
            working = false
        }
    }
}
