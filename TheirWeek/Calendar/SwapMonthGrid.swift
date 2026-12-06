import SwiftUI

/// Selection uses the request's eligible nights and the children's agreed overnight assignments.
struct SwapMonthGrid: View {
    let day: FamilyDay
    let parents: [CalendarMonthParent]
    let choice: (Date) -> SwapSchedule.Choice
    let identifierPrefix: String
    let month: Date
    @State private var today = DevelopmentFixture.calendarNow
    let selected: Set<String>
    let moveMonth: (Int) -> Void
    let tapNight: (Date) -> Void

    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    @Environment(\.displayScale) private var displayScale
    @ScaledMetric(relativeTo: .body) private var bandHeight: CGFloat = 28
    @ScaledMetric(relativeTo: .caption2) private var todaySize: CGFloat = 10

    private var topGap: CGFloat { max(16, 44 - bandHeight, ceil(todaySize * 1.25) + 2) }

    var body: some View {
        if let columns = CalendarMonthDates(containing: month, day: day) {
            // SwiftUI can ask each row for its content repeatedly while negotiating a sheet detent.
            // Project the schedule once for this month before giving those rows to the layout.
            let nights = (0..<(columns.weekCount * 7)).map { index in
                columns.date(at: index).map { date in (date, choice(date)) }
            }
            VStack(alignment: .leading, spacing: 0) {
                CalendarMonthHeader(title: day.format(columns.start, style: .dateTime.month(.wide).year().locale(locale)),
                                    font: .title3.weight(.semibold), arrowColor: .accentColor,
                                    identifier: identifierPrefix + "-month-title", moveMonth: moveMonth)
                    .padding(.leading, 3)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 18) { caregiverKey }.fixedSize()
                    VStack(alignment: .leading, spacing: 6) { caregiverKey }
                }
                .padding(.leading, 3)
                .padding(.bottom, 14)
                CalendarWeekdayHeadings(day: day)
                ForEach(0..<columns.weekCount, id: \.self) { week in
                    HStack(spacing: 0) {
                        ForEach(0..<7, id: \.self) { column in
                            let index = week * 7 + column
                            if let (date, choice) = nights[index] {
                                nightButton(date, choice: choice, first: column == 0 || index == columns.firstColumn,
                                            last: column == 6 || index == columns.firstColumn + columns.dayCount - 1)
                            } else {
                                Color.clear.frame(minWidth: 0, maxWidth: .infinity)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                    .frame(height: topGap + bandHeight)
                }
                Divider().padding(.top, 12).padding(.horizontal, 3)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) { statusKey }.fixedSize()
                    VStack(alignment: .leading, spacing: 6) { statusKey }
                }
                .padding(.leading, 3)
                .padding(.top, 8)
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)
            .padding(.bottom, 12)
            .background(Color(uiColor: .quaternarySystemFill), in: .rect(cornerRadius: 18))
            .refreshCalendarDate($today, in: day.calendar)
        }
    }

    @ViewBuilder private var caregiverKey: some View {
        ForEach(parents, id: \.caregiverID) { parent in
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(CalendarMonthParent.color(scheme: scheme, sage: parent.isSage, swatch: true))
                    .frame(width: 12, height: 12)
                    .overlay(alignment: .bottom) {
                        if differentiate && parent.isSage { caregiverMark.padding(.bottom, 2) }
                    }
                    .accessibilityHidden(true)
                Text(parent.name).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Calendar key, \(parent.name)")
        }
    }

    @ViewBuilder private var statusKey: some View {
        ForEach([SwapCellState.available, .selected, .pending], id: \.self) { state in
            HStack(spacing: 5) {
                let shape = UnevenRoundedRectangle(cornerRadii: .init(topLeading: 3, bottomLeading: 3,
                                                                       bottomTrailing: 3, topTrailing: 3))
                shape.fill(Color.secondary.opacity(0.32))
                    .overlay { stateMark(state, shape: shape, inset: 0.75) }
                    .frame(width: 20, height: 14)
                    .accessibilityHidden(true)
                Text(state.key).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func nightButton(_ date: Date, choice: SwapSchedule.Choice, first: Bool, last: Bool) -> some View {
        let key = day.key(date)
        let state: SwapCellState = if choice.reservation != nil { .pending }
            else if !choice.isAvailable { .unavailable }
            else if selected.contains(key) { .selected }
            else { .available }
        let current = day.calendar.isDate(date, inSameDayAs: today)
        let past = date < day.calendar.startOfDay(for: today)
        let shape = bandShape(first: first, last: last, insideRadius: 0)
        return Button { tapNight(date) } label: {
            VStack(spacing: 0) {
                ZStack(alignment: .bottom) {
                    Color.clear
                    if current {
                        CalendarTodayMarker(label: CalendarTodayMarker.label(in: locale), size: todaySize)
                            .padding(.bottom, 1)
                    }
                }
                .frame(height: topGap)
                ZStack {
                    caregiverFill(choice.night, state: state, past: past)
                        .clipShape(shape)
                    if !first {
                        Rectangle().fill(Color.primary.opacity(contrast == .increased ? 0.25 : 0.11))
                            .frame(width: 1 / displayScale, height: bandHeight * 0.64)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    stateMark(state, shape: bandShape(first: first, last: last, insideRadius: 3), inset: 1.25)
                        .clipShape(shape)
                    Text(day.calendar.component(.day, from: date).formatted(.number.locale(locale)))
                        .font(.body.monospacedDigit().weight(current || state == .selected ? .semibold : .regular))
                        .lineLimit(1).minimumScaleFactor(0.45)
                        .foregroundStyle(past || state == .unavailable ? Color.primary.opacity(contrast == .increased ? 0.78 : 0.64) : .primary)
                        .padding(.horizontal, 2)
                }
                .frame(height: bandHeight)
            }
            .frame(minWidth: 0, maxWidth: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(spokenLabel(date, choice: choice, current: current))
        .accessibilityValue(spokenValue(state, reason: choice.feedbackReason))
        .accessibilityHint(state == .available ? "Select night" : state == .selected ? "Deselect night" : "Show details for this night")
        .accessibilityAddTraits(state == .selected ? .isSelected : [])
        .accessibilityIdentifier(identifierPrefix + "-night-" + key)
    }

    private func bandShape(first: Bool, last: Bool, insideRadius: CGFloat) -> UnevenRoundedRectangle {
        let start = first ? bandHeight / 2 : insideRadius
        let end = last ? bandHeight / 2 : insideRadius
        return UnevenRoundedRectangle(topLeadingRadius: start, bottomLeadingRadius: start,
                                      bottomTrailingRadius: end, topTrailingRadius: end)
    }

    private func caregiverFill(_ night: SwapSchedule.Night, state: SwapCellState, past: Bool) -> some View {
        HStack(spacing: 0) {
            if night.groups.isEmpty { Color.clear }
            ForEach(night.groups) { group in
                if let parent = group.parent {
                    let ink = CalendarMonthParent.calendarBandColor(scheme: scheme, contrast: contrast, sage: parent.isSage)
                    let opacity: Double = if past { contrast == .increased ? 0.63 : 0.42 }
                        else if state == .unavailable { contrast == .increased ? 0.68 : 0.46 }
                        else if state == .pending { 0.72 } else { 1 }
                    ink.opacity(opacity)
                        .overlay(alignment: .bottom) {
                            if differentiate && parent.isSage { caregiverMark.padding(.bottom, 3.5) }
                        }
                } else {
                    Color.clear
                }
            }
        }
    }

    // Keep diagonal strokes exclusive to pending requests when colors are hard to distinguish.
    private var caregiverMark: some View {
        Capsule().fill(.primary.opacity(0.85)).frame(width: 6, height: 1.5)
            .accessibilityHidden(true)
    }

    @ViewBuilder private func stateMark(_ state: SwapCellState, shape: UnevenRoundedRectangle, inset: CGFloat) -> some View {
        switch state {
        case .available:
            shape.inset(by: inset)
                .strokeBorder(style: StrokeStyle(lineWidth: contrast == .increased ? 1.5 : 1, dash: [3.5, 3]))
                .foregroundStyle(Color.primary.opacity(contrast == .increased ? 0.92 : 0.67))
        case .selected:
            shape.inset(by: inset).strokeBorder(.primary, lineWidth: contrast == .increased ? 2.5 : 1.8)
        case .pending:
            Canvas { context, size in
                let spacing = max(6, size.width / 2.4)
                let slant = min(size.height * 0.66, size.width * 0.5)
                var strokes = Path()
                for x in stride(from: -slant, through: size.width, by: spacing) {
                    strokes.move(to: CGPoint(x: x, y: size.height))
                    strokes.addLine(to: CGPoint(x: x + slant, y: 0))
                }
                context.stroke(strokes, with: .color(.primary.opacity(contrast == .increased ? 0.62 : 0.42)), lineWidth: 1.2)
            }
            .clipShape(shape)
        case .unavailable:
            EmptyView()
        }
    }

    private func spokenLabel(_ date: Date, choice: SwapSchedule.Choice, current: Bool) -> String {
        var parts = [day.fullDate(date)]
        if current { parts.append(CalendarTodayMarker.label(in: locale)) }
        if choice.night.isSplit {
            parts.append(String(localized: "Split night"))
            for group in choice.night.groups {
                parts.append(group.children.formatted(.list(type: .and).locale(locale)) + ", " + group.heading)
            }
        } else if let parent = choice.night.singleParent {
            parts.append(String(localized: "Overnight with \(parent.name)"))
        } else {
            parts.append(String(localized: "Unscheduled"))
        }
        return parts.joined(separator: ", ")
    }

    private func spokenValue(_ state: SwapCellState, reason: String?) -> String {
        switch state {
        case .available: String(localized: "Available")
        case .selected: ""
        case .pending: reason ?? String(localized: "Pending request")
        case .unavailable: [String(localized: "Unavailable"), reason].compactMap { $0 }.joined(separator: ". ")
        }
    }
}

private enum SwapCellState: Hashable {
    case available, selected, pending, unavailable

    var key: LocalizedStringKey {
        switch self {
        case .available: "Available"
        case .selected: "Selected"
        case .pending: "Pending request"
        case .unavailable: "Unavailable"
        }
    }
}
