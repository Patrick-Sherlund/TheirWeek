import SwiftUI

struct HomeDetail: View {
    let destination: HomeDestination
    let cycles: [String: CustodyCycle]
    let now: Date
    let close: () -> Void
    @Environment(AppStore.self) private var store
    @Environment(\.locale) private var locale
    @State private var selectedEvent: EventRoute?
    private struct EventRoute: Hashable {
        let recordID: String
        let originalDate: String

        init(_ item: CalendarOccurrence) {
            recordID = item.record.id
            originalDate = item.originalDate
        }
    }
    private var day: FamilyDay { FamilyDay(zone: store.familyZone) }

    @ViewBuilder var body: some View {
        switch destination {
        case .requests:
            CalendarScheduleRequestList()
        case .request(let id):
            ProposalDetail(proposalID: id)
        case .activity:
            HomeActivityHistory(close: close) { item in eventDetail(EventRoute(item), backTitle: "Activity") }
        case .events:
            eventsList
        case .event(let item):
            eventDetail(EventRoute(item))
        }
    }

    private var eventsList: some View {
        let familyID = store.familyID ?? ""
        let children = store.children.filter { $0.familyID == familyID }.map(CustodySetupChild.init)
        let events = HomeSnapshot.eligibleEvents(in: store.records.filter { $0.familyID == familyID },
                                                now: now, day: day, childIDs: Set(children.map(\.id)))
        return NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if events.isEmpty {
                        Text("No events in the next 7 days.").foregroundStyle(.secondary)
                    }
                    ForEach(events) { item in
                        HomeEventCard(summary: HomeEventSummary(occurrence: item, children: children, day: day,
                                                               now: now, locale: locale)) {
                            selectedEvent = EventRoute(item)
                        }
                        .accessibilityIdentifier("home-list-event-" + item.id)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityIdentifier("home-events-list")
            .requestFeedbackDestination(item: $selectedEvent) { eventDetail($0, backTitle: "Events") }
            .navigationTitle("Events")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if selectedEvent == nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        CalendarSheetCloseButton(action: close).accessibilityIdentifier("home-events-close")
                    }
                    .withoutSharedToolbarBackground()
                }
            }
            .modalSheetPage()
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .modalSheetSurface()
    }

    @ViewBuilder private func eventDetail(_ item: EventRoute, backTitle: LocalizedStringKey? = nil) -> some View {
        if let record = store.records.first(where: { $0.id == item.recordID && $0.familyID == (store.familyID ?? "") }),
           let value = EventSchedule.value(forOriginalDate: item.originalDate, in: record, day: day) {
            let occurrence = CalendarOccurrence(record: record, originalDate: item.originalDate, value: value)
            CalendarEventEditor(date: value.date, children: store.children, day: day, today: DevelopmentFixture.calendarNow,
                                month: eventMonth, occurrence: occurrence, backTitle: backTitle ?? "Events",
                                closeDetails: backTitle == nil ? nil : close)
        } else {
            ContentUnavailableView("Event no longer available", systemImage: "calendar")
                .presentationDragIndicator(.visible)
        }
    }

    private func eventMonth(_ date: Date, children: [FamilyRecord]) -> CalendarMonth {
        let timeline = CustodyTimeline(records: store.records, zone: store.familyZone)
        return CalendarMonth(containing: date, day: day, children: children.map(CustodySetupChild.init),
                             familyChildren: store.children.map(CustodySetupChild.init),
                             allChildren: children.count == store.children.count, records: store.records, filter: "Custody") { id, night in
            timeline.monthCustody(on: day.key(night), child: id, device: cycles[id])
        }
    }
}

private struct HomeActivityHistory<EventDetail: View>: View {
    let close: () -> Void
    @ViewBuilder let eventDetail: (CalendarOccurrence) -> EventDetail
    @Environment(AppStore.self) private var store
    @State private var selectedID: String?

    var body: some View {
        NavigationStack {
            TimelineView(.everyMinute) { _ in
                let now = DevelopmentFixture.calendarNow
                let day = FamilyDay(zone: store.familyZone)
                let records = store.records.filter { $0.familyID == (store.familyID ?? "") }
                let children = Set(records.lazy.filter { $0.kind == "child" }.map(\.id))
                let items = HomeSnapshot.activity(in: records, now: now, day: day, childIDs: children)
                List(items) { item in
                    HomeActivityRow(item: item, day: day, now: now) { selectedID = item.id }
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(ModalSheetColors.card)
                }
                .scrollContentBackground(.hidden)
                .overlay {
                    if items.isEmpty { ContentUnavailableView("No recent activity", systemImage: "clock") }
                }
                .accessibilityIdentifier("home-activity-history")
                .requestFeedbackDestination(item: $selectedID) { id in
                    switch items.first(where: { $0.id == id }) {
                    case .event(let occurrence, _):
                        eventDetail(occurrence)
                    case .decision(let record, _):
                        PendingScheduleRequestDetail(proposalID: record.id, backTitle: "Activity",
                                                     back: { selectedID = nil }, close: close)
                    case nil:
                        ContentUnavailableView("Activity no longer available", systemImage: "clock")
                            .toolbar {
                                ToolbarItem(placement: .topBarTrailing) { CalendarSheetCloseButton(action: close) }
                            }
                    }
                }
            }
            .navigationTitle("Recent activity")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if selectedID == nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        CalendarSheetCloseButton(action: close)
                            .accessibilityIdentifier("home-activity-history-close")
                    }
                    .withoutSharedToolbarBackground()
                }
            }
            .modalSheetPage()
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .modalSheetSurface()
    }
}
