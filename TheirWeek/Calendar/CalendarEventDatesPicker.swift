import SwiftUI

/// A staged, inclusive range in the same civil calendar used to store the event's dates.
struct EventDateSelection {
    enum Endpoint: Hashable { case start, end }

    let day: FamilyDay
    private(set) var range: ClosedRange<Date>
    var active: Endpoint

    init(start: Date, end: Date, day: FamilyDay, active: Endpoint) {
        self.day = day
        let first = day.calendar.startOfDay(for: start)
        range = first...max(first, day.calendar.startOfDay(for: end))
        self.active = active
    }

    func date(for endpoint: Endpoint) -> Date {
        endpoint == .start ? range.lowerBound : range.upperBound
    }

    var dayCount: Int {
        (day.calendar.dateComponents([.day], from: range.lowerBound, to: range.upperBound).day ?? 0) + 1
    }

    mutating func select(_ date: Date) -> Bool {
        let selected = day.calendar.startOfDay(for: date)
        switch active {
        case .start:
            range = selected...max(selected, range.upperBound)
            active = .end
        case .end:
            guard selected >= range.lowerBound else { return false }
            range = range.lowerBound...selected
        }
        return true
    }
}

struct CalendarEventDatesPicker: View {
    let day: FamilyDay
    let allDay: Bool
    let parents: [CalendarMonthParent]
    let showsCustody: Bool
    let month: (Date) -> CalendarMonth
    let stage: (ClosedRange<Date>?) -> Void
    let apply: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var scheme
    @Environment(Appearance.self) private var appearance
    @AccessibilityFocusState private var focusedEndpoint: EventDateSelection.Endpoint?
    @State private var selection: EventDateSelection
    @State private var visibleMonth: Date
    @State private var invalidEnd = false
    @State private var today = DevelopmentFixture.calendarNow

    init(start: Date, end: Date, active: EventDateSelection.Endpoint, allDay: Bool, day: FamilyDay,
         parents: [CalendarMonthParent], showsCustody: Bool, month: @escaping (Date) -> CalendarMonth,
         stage: @escaping (ClosedRange<Date>?) -> Void, apply: @escaping () -> Void) {
        self.day = day
        self.allDay = allDay
        self.parents = parents
        self.showsCustody = showsCustody
        self.month = month
        self.stage = stage
        self.apply = apply
        let draft = EventDateSelection(start: start, end: end, day: day, active: active)
        _selection = State(initialValue: draft)
        let activeDate = draft.date(for: draft.active)
        _visibleMonth = State(initialValue: day.calendar.dateInterval(of: .month, for: activeDate)?.start ?? activeDate)
    }

    var body: some View {
        CalendarEventPickerSheet(title: "Dates", doneID: "event-range-done", initialContentHeight: 450,
                                 footerAction: true, cancel: { stage(nil) }, apply: apply) {
            VStack(alignment: .leading, spacing: 12) {
                endpointControls
                if invalidEnd {
                    Text(validationMessage)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("event-range-error")
                }
                CalendarMonthCard(month: month(visibleMonth), day: day, today: today, parents: parents,
                                  selectedDate: nil, showsCustody: showsCustody, moveMonth: moveMonth,
                                  openDay: choose, eventSelection: .init(range: selection.range, selectingStart: selection.active == .start))
                Text(countLabel)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 3)
                    .accessibilityIdentifier("event-range-count")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .refreshCalendarDate($today, in: day.calendar)
    }

    private var countLabel: String {
        if allDay {
            let count = selection.dayCount
            return count == 1 ? String(localized: "1 day") : String(localized: "\(count) days")
        }
        let count = day.eventDateOffset(from: selection.range.lowerBound, to: selection.range.upperBound) + 1
        return count == 1 ? String(localized: "1 calendar date") : String(localized: "\(count) calendar dates")
    }

    private var endpointControls: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 6))
        return layout {
            endpointButton(.start)
            endpointButton(.end)
        }
    }

    private func endpointButton(_ endpoint: EventDateSelection.Endpoint) -> some View {
        let label: LocalizedStringKey = endpoint == .start ? "Starts" : "Ends"
        let date = selection.date(for: endpoint)
        let name = endpointDateLabel(date)
        let active = endpoint == selection.active
        let accent = appearance.tint(for: scheme)
        let shape = RoundedRectangle(cornerRadius: 12)
        return Button {
            selection.active = endpoint
            visibleMonth = day.calendar.dateInterval(of: .month, for: date)?.start ?? date
            invalidEnd = false
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(label).font(.subheadline.weight(.semibold))
                    .foregroundStyle(active ? accent : .secondary)
                Text(name).font(.headline)
                    .foregroundStyle(active ? accent : .primary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
            .background(active ? accent.opacity(0.14) : ModalSheetColors.card, in: shape)
            .overlay { if active { shape.strokeBorder(accent, lineWidth: 1.5) } }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
        .accessibilityValue(name)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier(endpoint == .start ? "event-range-start" : "event-range-end")
        .accessibilityFocused($focusedEndpoint, equals: endpoint)
    }

    private func endpointDateLabel(_ date: Date) -> String {
        let style = Date.FormatStyle.dateTime.month(.abbreviated).day().locale(locale)
        let crossesYears = !day.calendar.isDate(selection.range.lowerBound, equalTo: selection.range.upperBound, toGranularity: .year)
        let otherYearInView = !day.calendar.isDate(date, equalTo: visibleMonth, toGranularity: .year)
        return day.format(date, style: crossesYears || otherYearInView ? style.year() : style)
    }

    private var validationMessage: String {
        String(localized: "Select an end date on or after \(endpointDateLabel(selection.range.lowerBound)).")
    }

    private func moveMonth(_ offset: Int) {
        if let next = day.calendar.date(byAdding: .month, value: offset, to: visibleMonth) {
            visibleMonth = next
        }
    }

    private func choose(_ date: Date) {
        let settingStart = selection.active == .start
        guard selection.select(date) else {
            invalidEnd = true
            AccessibilityNotification.Announcement(validationMessage).post()
            return
        }
        invalidEnd = false
        stage(selection.range)
        if settingStart { focusedEndpoint = .end }
    }
}
