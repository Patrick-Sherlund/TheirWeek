import SwiftUI

/// The printed part of the weekly card, shared by the live controls and both faces of a turn.
struct CalendarWeekPage: View {
    let week: CalendarWeek
    let day: FamilyDay
    let today: Date
    let parents: [CalendarMonthParent]
    let selectedKey: String
    let isDecorative: Bool
    let presentation: CalendarWeekPresentation
    let selectDate: (String) -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    @Environment(\.locale) private var locale
    @ScaledMetric(relativeTo: .body) private var bandHeight: CGFloat = 28
    @ScaledMetric(relativeTo: .caption2) private var todaySize: CGFloat = 10
    private var todayKey: String { day.key(today) }
    private var todayLabel: String { CalendarTodayMarker.label(in: locale) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            // The day cells already reserve a caption above each numeral.
            VStack(spacing: -2) {
                CalendarWeekdayHeadings(day: day)
                HStack(spacing: 0) {
                    ForEach(Array(week.days.enumerated()), id: \.element.key) { index, entry in
                        dateButton(entry, at: index)
                    }
                }
            }
            if !parents.isEmpty {
                Divider().padding(.top, 7).padding(.bottom, 3)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 18) { legend }
                        .fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 4) { legend }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func dateButton(_ entry: CalendarWeek.Day, at index: Int) -> some View {
        let selected = selectedKey == entry.key
        let isToday = todayKey == entry.key
        let assigned = hasAssignment(entry)
        let leading = index == 0 || hasAssignment(week.days[index - 1]) != assigned
        let trailing = index == week.days.count - 1 || hasAssignment(week.days[index + 1]) != assigned
        let height = max(28, bandHeight)
        let shape = CalendarDayCell.bandShape(height: height, leading: leading, trailing: trailing)
        let selection: CalendarDayCell.Selection = selected
            ? (assigned ? .band(leading: leading, trailing: trailing) : .unbanded)
            : .none
        let past = CalendarDayCell.usesPastInk(on: entry.date, today: today, in: day.calendar)
        let footer: CGFloat = presentation == .stayDetails ? 0 : (week.days.contains(where: \.hasEvents) ? 10 : 2)

        let cell = CalendarDayCell(number: day.calendar.component(.day, from: entry.date), font: .body,
                        numberHeight: height, topInset: CalendarDayCell.captionHeight(size: todaySize),
                        todaySize: todaySize, todayLabel: isToday ? todayLabel : nil,
                        isPast: past, selection: selection)
            .background(alignment: .bottom) {
                if presentation != .placeholder {
                    HStack(spacing: 0) {
                        if entry.owners.isEmpty {
                            Color(uiColor: .tertiarySystemFill)
                        } else {
                            ForEach(entry.owners) { group in
                                if let parent = group.caregiver(in: parents) {
                                    CalendarMonthParent.calendarBandColor(scheme: scheme, contrast: contrast, sage: parent.isSage, past: past)
                                        .overlay { if differentiate && parent.isSage { CalendarStripes() } }
                                } else {
                                    Color(uiColor: .tertiarySystemFill)
                                }
                            }
                        }
                    }
                    .frame(height: height)
                    .clipShape(shape)
                }
            }
            .padding(.bottom, footer)
            .overlay(alignment: .bottom) {
                if presentation == .calendar && entry.hasEvents {
                    Circle().fill(CalendarDayCell.numeralInk(past: false, scheme: scheme, contrast: contrast))
                        .frame(width: 4, height: 4)
                        .padding(.bottom, 2)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 44)
            .contentShape(.rect)

        if isDecorative {
            cell
        } else {
            Button { selectDate(entry.key) } label: { cell }
                .buttonStyle(.plain)
                .accessibilityLabel(day.fullDate(entry.date))
                .accessibilityValue(accessibilitySummary(entry))
                .accessibilityAddTraits(selected ? [.isSelected] : [])
                .accessibilityHint(presentation == .calendar ? "Opens day details" : "Select this date")
                .accessibilityIdentifier("week-date-" + entry.key)
        }
    }

    private func hasAssignment(_ entry: CalendarWeek.Day) -> Bool {
        presentation != .placeholder && entry.owners.contains { $0.ownerID != nil }
    }

    private func accessibilitySummary(_ entry: CalendarWeek.Day) -> String {
        var parts: [String] = []
        if todayKey == entry.key { parts.append(todayLabel) }
        guard presentation != .placeholder else { return parts.joined(separator: ". ") }
        for owner in entry.owners {
            let assignment = owner.ownerID.map { _ in owner.caregiver(in: parents)?.name ?? String(localized: "Co-parent") }
            parts.append(owner.overnightLabel(parentName: assignment, includeChildren: true))
        }
        if presentation == .calendar && entry.hasEvents { parts.append(String(localized: "Event")) }
        return parts.joined(separator: ". ")
    }

    @ViewBuilder private var legend: some View {
        ForEach(parents, id: \.caregiverID) { parent in
            HStack(spacing: 6) {
                CalendarWeekSwatch(parent: parent, size: 10)
                Text(parent.name)
            }
        }
        if week.days.contains(where: { $0.owners.contains { $0.ownerID == nil } }) {
            HStack(spacing: 6) {
                CalendarWeekSwatch(parent: nil, size: 10)
                Text("Unassigned")
            }
        }
    }
}
