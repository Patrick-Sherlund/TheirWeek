import SwiftUI

extension CalendarBrowsingState {
    func weekAnchor(in day: FamilyDay, today: Date) -> Date {
        if let selected = selectedDateKey.flatMap(day.date) { return selected }
        if let month = monthKey.flatMap(day.date), !day.calendar.isDate(month, equalTo: today, toGranularity: .month) { return month }
        return today
    }
}

/// A verified parent can browse civil dates before the first usable calendar snapshot arrives.
struct CalendarSnapshotStatus: View {
    @Binding var browsing: CalendarBrowsingState
    let day: FamilyDay
    let isLoading: Bool
    let retry: () -> Void
    let signOut: () -> Void
    @State private var today = DevelopmentFixture.calendarNow

    private var anchor: Date {
        if browsing.mode == .week { return browsing.weekAnchor(in: day, today: today) }
        return browsing.selectedDateKey.flatMap(day.date) ?? browsing.monthKey.flatMap(day.date) ?? today
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Spacer()
                        CalendarModePicker(mode: browsing.mode) { browsing.mode = $0 }
                    }
                    if browsing.mode == .week {
                        CalendarWeekPager(date: anchor, day: day, project: { date in
                            CalendarWeek(containing: date, day: day, children: [], familyChildren: [], records: [],
                                         filter: "All", timeline: CustodyTimeline(records: [], zone: day.calendar.timeZone),
                                         deviceCycles: [:])
                        }, navigate: select) { week, paging in
                            CalendarWeekStrip(week: week, day: day, today: today, parents: [], selectedKey: day.key(anchor),
                                              selectDate: { key in if let date = day.date(key) { select(date) } },
                                              paging: paging, goToToday: { select(today) }, presentation: .placeholder)
                        }
                    } else {
                        let month = CalendarMonth(containing: anchor, day: day, children: [], records: [], filter: "All") { _, _ in DayCustody() }
                        CalendarMonthCard(month: month, day: day, today: today, parents: [], selectedDate: anchor, showsCustody: false,
                                          moveMonth: { offset in
                                              if let date = day.calendar.date(byAdding: .month, value: offset, to: anchor) { select(date) }
                                          }, openDay: select)
                    }
                    if isLoading {
                        ProgressView("Loading calendar…")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical)
                            .accessibilityIdentifier("week-calendar-loading")
                    } else {
                        VStack(spacing: 6) {
                            Text("Couldn’t load the calendar. Check your connection.")
                                .multilineTextAlignment(.center)
                                .accessibilityIdentifier("week-calendar-unavailable")
                            Button("Retry", action: retry)
                                .frame(minHeight: 44)
                                .accessibilityIdentifier("week-calendar-retry")
                            Button("Sign out", action: signOut)
                                .frame(minHeight: 44)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical)
                    }
                }.padding(.horizontal)
            }
            .navigationTitle("Calendar")
            .refreshCalendarDate($today, in: day.calendar)
        }
    }

    private func select(_ date: Date) {
        let key = day.key(date)
        browsing.selectedDateKey = key
        browsing.monthKey = key
    }
}
