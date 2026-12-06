import SwiftUI

struct CalendarMonthParent {
    /// Lookup used by existing custody agreements, profile photos, and authenticated decisions.
    let id: String
    let name: String
    let isSelf: Bool
    let isSage: Bool
    var roleID: String? = nil
    /// Identity of a caregiver row within its family. A joining account occupies
    /// the existing role, so its legend, picker and night-range rows keep their keys.
    var caregiverID: String { roleID ?? id }

    static func setupCaregiver(participant: String, name: String, account: String, organizer: String, organizerSage: Bool) -> Self {
        let isOrganizer = participant == organizer
        return Self(id: participant, name: name, isSelf: participant == account, isSage: isOrganizer ? organizerSage : !organizerSage,
                    roleID: isOrganizer ? organizer : "co-parent")
    }

    @MainActor static func name(for id: String, in parents: [Self], agreement: FamilyRecord?, store: AppStore) -> String {
        if let agreement, let name = ScheduleRequestScope.participantName(id, in: agreement, store: store) { return name }
        if let parent = parents.first(where: { $0.id == id }) { return parent.name }
        return store.caregiverDisplayName(for: id) ?? "Caregiver"
    }

    @MainActor func pickerName(in parents: [Self], store: AppStore) -> String {
        store.caregiverPickerName(for: id, name: name, among: parents.map { (id: $0.id, name: $0.name) })
    }

    func textColor(in palette: FamilySetupPalette) -> Color {
        if palette.contrast == .increased { return palette.ink }
        if palette.scheme == .dark && !isSage { return Color(red: 0.46, green: 0.56, blue: 0.72) }
        return Self.color(scheme: palette.scheme, sage: isSage, swatch: true)
    }

    func pickupRecipientColor(in palette: FamilySetupPalette) -> Color {
        guard palette.scheme == .dark, palette.contrast == .standard else { return textColor(in: palette) }
        return isSage
            ? Color(.sRGB, red: 164/255, green: 196/255, blue: 170/255)
            : Color(.sRGB, red: 163/255, green: 196/255, blue: 232/255)
    }

    // A family's colors stay the same when the other parent opens the calendar.
    // Use explicit family names when supplied and stable account IDs for other families.
    @MainActor static func family(in store: AppStore) -> [CalendarMonthParent] {
        let ids = store.role == "parent" ? [store.accountID, store.coParentID ?? "co-parent"] :
            store.members.filter { $0.role == "parent" && $0.familyID == store.familyID }.map(\.id)
        if let membership = store.organizerCalendarMembership, let organizer = membership.calendarOrganizer,
           let organizerSage = membership.organizerSage {
            return ids.map { id in
                Self.setupCaregiver(participant: id, name: store.custodyName(id), account: store.accountID,
                                    organizer: organizer, organizerSage: organizerSage)
            }.sorted { !$0.isSage && $1.isSage }
        }
        func colorOrder(for id: String) -> Int {
            // Preserve the existing Mom/Dad palette for a chosen family label.
            // Shortening a personal display name must not change a caregiver’s swatch.
            let label = store.members.first(where: { $0.id == id })?.name ??
                (id == "co-parent" ? store.coParentInviteBook.current(store.coParentInviteScope)?.contact.displayName : nil)
            return switch label?.trimmed.lowercased() {
            case "mom": 0
            case "dad": 2
            default: 1
            }
        }
        return ids.sorted {
            (colorOrder(for: $0), $0) < (colorOrder(for: $1), $1)
        }.enumerated().map { index, id in
            CalendarMonthParent(id: id, name: store.custodyName(id), isSelf: id == store.accountID, isSage: index == 1)
        }
    }

    static func calendarBandColor(scheme: ColorScheme, contrast: ColorSchemeContrast, sage: Bool, past: Bool = false) -> Color {
        if scheme == .light {
            let fill = color(scheme: scheme, sage: sage, swatch: false)
            return past ? fill.opacity(contrast == .increased ? 0.70 : 0.50) : fill
        }
        if past {
            if contrast == .increased {
                return sage ? Color(red: 52/255, green: 76/255, blue: 59/255) :
                    Color(red: 47/255, green: 66/255, blue: 91/255)
            }
            return sage ? Color(red: 52/255, green: 63/255, blue: 56/255) :
                Color(red: 47/255, green: 59/255, blue: 75/255)
        }
        if contrast == .increased {
            return sage ? Color(red: 67/255, green: 121/255, blue: 83/255) :
                Color(red: 70/255, green: 105/255, blue: 160/255)
        }
        return sage ? Color(red: 70/255, green: 110/255, blue: 82/255) :
            Color(red: 65/255, green: 96/255, blue: 135/255)
    }

    static func color(scheme: ColorScheme, sage: Bool, swatch: Bool) -> Color {
        switch (scheme, sage, swatch) {
        case (.dark, false, false): Color(red: 0.18, green: 0.24, blue: 0.35)
        case (.dark, true, false): Color(red: 0.25, green: 0.32, blue: 0.26)
        case (.dark, false, true): Color(red: 0.42, green: 0.52, blue: 0.68)
        case (.dark, true, true): Color(red: 0.51, green: 0.61, blue: 0.50)
        case (_, false, false): Color(red: 0.82, green: 0.86, blue: 0.92)
        case (_, true, false): Color(red: 0.81, green: 0.87, blue: 0.80)
        case (_, false, true): Color(red: 0.36, green: 0.44, blue: 0.57)
        case (_, true, true): Color(red: 0.38, green: 0.48, blue: 0.36)
        }
    }
}

enum CalendarMonthColors {
    static func card(scheme: ColorScheme, contrast: ColorSchemeContrast) -> Color {
        scheme == .dark && contrast == .standard ? Color(red: 29/255, green: 29/255, blue: 31/255) :
            Color(uiColor: .secondarySystemBackground)
    }

    static func range(scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 84/255, green: 79/255, blue: 72/255) : Color(red: 0.94, green: 0.89, blue: 0.80)
    }
}

struct CalendarMonthCard: View {
    enum RotationDisplay { case preview, startDate, fullCycle }
    enum PageDisplay { case calendar, gridOnly }

    struct EventSelection {
        let range: ClosedRange<Date>
        let selectingStart: Bool
    }

    let month: CalendarMonth
    let day: FamilyDay
    let today: Date
    let parents: [CalendarMonthParent]
    let selectedDate: Date?
    let showsCustody: Bool
    var moveMonth: ((Int) -> Void)? = nil
    var openDay: ((Date) -> Void)? = nil
    var eventSelection: EventSelection? = nil
    var handoffChildrenSummary: String? = nil

    var rotation: RotationDisplay? = nil
    var isStayStrip = false
    var pageDisplay: PageDisplay? = nil
    var pageTurn: CalendarPageTurn<CalendarMonth>? = nil
    var hasCustodySchedule = false
    var pageOffset: CGFloat = 0
    private struct PageScroll: Equatable {
        let month: Date
        let offset: CGFloat
        let fraction: CGFloat
    }
    @State private var pageScroll: PageScroll?

    private var compactRows: Bool { rotation == .preview || isStayStrip }

    private var isPicker: Bool { eventSelection != nil || handoffChildrenSummary != nil || rotation == .startDate }
    private var isEditor: Bool { isPicker || rotation != nil || isStayStrip }
    private var monthIdentifier: String {
        switch rotation {
        case .startDate: "schedule-start-month"
        case .fullCycle: "schedule-cycle-month"
        default: "calendar-month-title"
        }
    }
    private var startDateInk: Color { appearance.tint(for: scheme) }
    @Environment(Appearance.self) private var appearance
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale
    @ScaledMetric(relativeTo: .title) private var monthTitleSize: CGFloat = 25
    @ScaledMetric(relativeTo: .body) private var numeralSize: CGFloat = 17
    @ScaledMetric(relativeTo: .body) private var bandHeight: CGFloat = 28
    @ScaledMetric(relativeTo: .body) private var fullCycleBandHeight: CGFloat = 36
    @ScaledMetric(relativeTo: .caption2) private var todaySize: CGFloat = 10

    private var todayLabel: String { CalendarTodayMarker.label(in: locale) }
    private var dayTopInset: CGFloat { CalendarDayCell.captionHeight(size: todaySize) }
    private var selectionWidth: CGFloat { CalendarDayCell.selectionWidth(contrast: contrast) }
    private var selectionInk: Color {
        CalendarDayCell.selectionInk(scheme: scheme, contrast: contrast)
    }
    private func isToday(_ entry: CalendarMonth.Day) -> Bool { day.calendar.isDate(entry.date, inSameDayAs: today) }
    private func isSelected(_ entry: CalendarMonth.Day) -> Bool {
        selectedDate.map { day.calendar.isDate($0, inSameDayAs: entry.date) } ?? false
    }
    private func eventIncludes(_ date: Date) -> Bool {
        guard let range = eventSelection?.range else { return false }
        return day.calendar.compare(date, to: range.lowerBound, toGranularity: .day) != .orderedAscending &&
            day.calendar.compare(date, to: range.upperBound, toGranularity: .day) != .orderedDescending
    }
    private func isEventEndpoint(_ date: Date) -> Bool {
        guard let range = eventSelection?.range else { return false }
        return day.calendar.isDate(date, inSameDayAs: range.lowerBound) || day.calendar.isDate(date, inSameDayAs: range.upperBound)
    }
    private func precedesToday(_ entry: CalendarMonth.Day) -> Bool {
        day.calendar.compare(entry.date, to: today, toGranularity: .day) == .orderedAscending
    }
    private func isPast(_ entry: CalendarMonth.Day) -> Bool {
        if rotation != nil || isStayStrip { return entry.overnightOwner == nil }
        return CalendarDayCell.usesPastInk(on: entry.date, today: today, in: day.calendar)
    }

    private func custodyInk(sage: Bool, past: Bool, stroke: Bool) -> Color {
        if stroke {
            let color = swatchInk(sage: sage)
            return past ? color.opacity(contrast == .increased ? 0.82 : 0.72) : color
        }
        return CalendarMonthParent.calendarBandColor(scheme: scheme, contrast: contrast, sage: sage, past: past)
    }

    private func swatchInk(sage: Bool) -> Color {
        if scheme == .dark && contrast == .standard {
            return sage ? Color(red: 126/255, green: 156/255, blue: 130/255) :
                Color(red: 105/255, green: 137/255, blue: 177/255)
        }
        return CalendarMonthParent.color(scheme: scheme, sage: sage, swatch: true)
    }

    var body: some View {
        if pageDisplay == .gridOnly {
            pageGrid
        } else if isStayStrip {
            VStack(alignment: .leading, spacing: 0) {
                CalendarWeekdayHeadings(day: day).padding(.bottom, 3)
                stayWeeks
            }
            .allowsHitTesting(false)
        } else if rotation == .preview {
            VStack(alignment: .leading, spacing: 0) {
                CalendarWeekdayHeadings(day: day)
                    .padding(.bottom, 3)
                weeks
                caregiverLegend
                    .foregroundStyle(.secondary)
                    .padding(.top, 18)
            }
        } else if eventSelection != nil {
            monthContent
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("event-range-calendar")
        } else {
            monthContent
        }
    }

    private var stayWeeks: some View {
        let firstMonth = day.calendar.dateInterval(of: .month, for: month.start)?.start ?? month.start
        let lastNight = month.stayNights?.upperBound ?? month.start
        let months = day.calendar.dateComponents([.month], from: firstMonth, to: lastNight).month ?? 0
        return LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(month.weeks.indices, id: \.self) { index in
                let week = month.weeks[index]
                VStack(alignment: .leading, spacing: 0) {
                    if months >= 2, month.weeks.count > 1, let label = stayWeekMonthLabel(week, isFirst: index == 0) {
                        Text(label)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.top, 4)
                    }
                    weekRow(week)
                }
            }
        }
    }

    private func stayWeekMonthLabel(_ week: CalendarMonth.Week, isFirst: Bool) -> String? {
        let nights = week.days.compactMap { $0 }.filter { month.stayNights?.contains($0.date) == true }
        guard let first = nights.first, let last = nights.last,
              isFirst || nights.contains(where: { $0.number == 1 }) else { return nil }
        return month.stayMonthHeading(day: day, locale: locale, range: first.date...last.date)
    }

    private var monthContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            monthHeader
                .padding(.horizontal, pageDisplay == .calendar ? CalendarScreen.surfaceInset : 0)
            if pageDisplay == .calendar, let pageTurn {
                CalendarTurningPages(turn: pageTurn, paper: cardFill) { page in
                    CalendarMonthCard(month: page.content, day: day, today: today, parents: parents,
                                      selectedDate: page.selection, showsCustody: showsCustody, pageDisplay: .gridOnly,
                                      pageOffset: scrollPosition(for: page.start)?.offset ?? 0)
                }
            } else if pageDisplay == .calendar {
                pageGrid
            } else {
                weekdayHeadings
                weeks
            }
        }
        .padding(.horizontal, pageDisplay == .calendar ? 0 : (isPicker ? 12 : 14))
        .padding(.top, 5)
        .padding(.bottom, isPicker ? 6 : 0)
        .background(cardFill, in: .rect(cornerRadius: pageDisplay == .calendar ? 0 : (isPicker ? 16 : 20)))
    }

    @ViewBuilder private var monthHeader: some View {
        if let moveMonth {
            CalendarMonthHeader(title: day.format(month.start, style: .dateTime.month(.wide).year()),
                                font: isPicker ? .title3.weight(.semibold) : .system(size: monthTitleSize, weight: .semibold),
                                arrowColor: isPicker ? appearance.tint(for: scheme) : .secondary,
                                identifier: monthIdentifier, pinsArrows: pageDisplay == .calendar, moveMonth: moveMonth)
        }
        if let handoffChildrenSummary {
            Text("Agreed schedule · " + handoffChildrenSummary).font(.subheadline).foregroundStyle(.secondary)
                .padding(.bottom, 8)
        }
        if showsCustody && (isEditor || hasCustodySchedule || month.weeks.contains(where: { week in
            week.days.contains { date in date?.nights.contains { $0.custody.overnightOwner != nil } == true }
        })) {
            caregiverLegend.padding(.bottom, 6)
        }
    }

    private var weeks: some View {
        ForEach(month.weeks) { week in weekRow(week) }
    }

    private var weekdayHeadings: some View {
        CalendarWeekdayHeadings(day: day)
            .padding(.top, 8)
            .padding(.bottom, isPicker ? 8 : 3)
    }

    private var pageGrid: some View {
        let height = 6 * max(44, dayTopInset + max(28, bandHeight) + 4) + 6
        let rows = CalendarPageWeekLayout(minimumHeight: height) { weeks }
        return VStack(alignment: .leading, spacing: 0) {
            weekdayHeadings
            if pageDisplay == .gridOnly {
                rows.fixedSize(horizontal: false, vertical: true)
                    .offset(y: -pageOffset)
                    .frame(height: height, alignment: .top)
                    .clipped()
            } else {
                ViewThatFits(in: .vertical) {
                    rows
                    // Extra event lanes and accessibility text can exceed the
                    // paper height. Keep those rows reachable inside the card.
                    ScrollView {
                        rows.onGeometryChange(for: PageScroll.self) { geometry in
                            let room = max(0, geometry.size.height - height)
                            let offset = min(room, max(0, -geometry.frame(in: .named("month-page-viewport")).minY))
                            return PageScroll(month: month.start, offset: offset, fraction: room > 0 ? offset / room : 0)
                        } action: { pageScroll = $0 }
                    }
                    .defaultScrollAnchor(UnitPoint(x: 0, y: scrollPosition(for: month.start)?.fraction ?? 0))
                    .coordinateSpace(.named("month-page-viewport"))
                }
                .frame(height: height, alignment: .top)
            }
        }
        // Both the live grid and each printed face carry their margins on the paper.
        .padding(.horizontal, CalendarScreen.surfaceInset)
    }

    private func scrollPosition(for month: Date) -> PageScroll? {
        pageScroll?.month == month ? pageScroll : nil
    }

    private var caregiverLegend: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 18) { legend }
                .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 6) { legend }
        }
    }

    private var cardFill: Color {
        if eventSelection != nil || handoffChildrenSummary != nil { return ModalSheetColors.card }
        return CalendarMonthColors.card(scheme: scheme, contrast: contrast)
    }

    @ViewBuilder private var legend: some View {
        let swatchSize: CGFloat = rotation == .preview ? 9 : 12
        let swatch = RoundedRectangle(cornerRadius: rotation == .preview ? swatchSize / 2 : 4)
        ForEach(parents, id: \.caregiverID) { parent in
            HStack(spacing: 6) {
                swatch
                    .fill(swatchInk(sage: parent.isSage))
                    .frame(width: swatchSize, height: swatchSize)
                    .overlay {
                        if differentiate && parent.isSage {
                            CalendarStripes().clipShape(swatch)
                        }
                    }
                Text(parent.name).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Calendar key, " + parent.name)
            .accessibilityIdentifier("custody-key-" + (parent.isSelf ? "self" : "other"))
        }
        if rotation == .startDate {
            HStack(spacing: 6) {
                Circle().strokeBorder(startDateInk, lineWidth: selectionWidth).frame(width: 12, height: 12)
                Text("Start date").font(.subheadline)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Calendar key, start date")
        }
        if handoffChildrenSummary != nil, month.weeks.contains(where: { $0.days.contains { entry in
            entry.map { Set($0.nights.map { $0.custody.overnightOwner }).count > 1 } == true
        } }) {
            HStack(spacing: 6) {
                splitHandoffFill(colors: parents.map { swatchInk(sage: $0.isSage) })
                    .frame(width: 12, height: 12).clipShape(.rect(cornerRadius: 4))
                Text("Split schedule").font(.subheadline)
            }
            .accessibilityElement(children: .combine)
        } else if handoffChildrenSummary == nil, month.weeks.contains(where: { !$0.splitRuns.isEmpty }) {
            let includesDaytimeSplit = month.weeks.contains { week in
                week.days.contains { $0.map { $0.isMixedDay && !$0.isSplitNight } == true }
            }
            HStack(spacing: 6) {
                splitNightMark(pastFraction: 0).frame(width: 16)
                Text(includesDaytimeSplit ? "Split day" : "Split night").font(.subheadline)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(includesDaytimeSplit ? "Split day, children with different caregivers" :
                                "Split night, children staying with different parents")
            .accessibilityIdentifier("custody-key-split")
        }
    }

    private func splitNightMark(pastFraction: CGFloat, edgeInset: CGFloat = 0) -> some View {
        VStack(spacing: 2) {
            ForEach(parents, id: \.caregiverID) { parent in
                custodyFill(Capsule(), sage: parent.isSage, pastFraction: pastFraction, stroke: true, edgeInset: edgeInset)
                    .frame(height: 2)
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func weekRow(_ week: CalendarMonth.Week) -> some View {
        let runs = showsCustody && handoffChildrenSummary == nil ? week.splitRuns : []
        let closures = isEditor ? [] : week.closureLanes
        let hasDot = week.days.contains { $0.map(showsDot) == true }
        let splitWithDot = week.days.contains { entry in
            guard let entry else { return false }
            return showsCustody && entry.isMixedDay && showsDot(entry)
        }
        let numberHeight = max(28, rotation == .fullCycle ? fullCycleBandHeight : bandHeight)
        let dotCenter: CGFloat = splitWithDot ? 13 : 6
        let markerBottom = hasDot ? dotCenter + 2 : (!runs.isEmpty ? 8 : 0)
        // Reserve the event dots and split marks inside their date's tap area.
        let footer = max(2, markerBottom + 2)
        let topInset: CGFloat = compactRows ? 4 : dayTopInset
        let rowHeight = max(compactRows ? 42 : 44, topInset + numberHeight + footer)

        return VStack(alignment: .leading, spacing: 0) {
            Group {
                if typeSize.isAccessibilitySize {
                    GeometryReader { geometry in
                        // Reserve space for two digits in every column, including the first nine days.
                        let cell = geometry.size.width / 7
                        let font = Font.system(size: min(numeralSize, max(12, floor((cell - 10) / 1.3))))
                        dateButtons(week, font: font, numberHeight: numberHeight, topInset: topInset, footer: footer, dotCenter: dotCenter)
                    }
                } else {
                    dateButtons(week, font: .body, numberHeight: numberHeight, topInset: topInset, footer: footer, dotCenter: dotCenter)
                }
            }
            .frame(height: rowHeight)
            .overlay(alignment: .bottom) {
                if eventSelection != nil {
                    rangeOutline(in: week, height: numberHeight)
                        .padding(.bottom, footer)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .background(alignment: .bottom) {
                if handoffChildrenSummary != nil {
                    handoffBands(week, height: numberHeight).padding(.bottom, footer)
                } else if showsCustody {
                    parentingBands(week, height: numberHeight).padding(.bottom, footer)
                }
            }
            .background(alignment: .bottom) {
                if !runs.isEmpty {
                    WeekColumns(ranges: runs.map(\.columns)) {
                        ForEach(runs, id: \.columns) { run in
                            let pastCount = run.columns.filter { week.days[$0].map(isPast) == true }.count
                            splitNightMark(pastFraction: CGFloat(pastCount) / CGFloat(run.columns.count), edgeInset: 3)
                                .frame(maxWidth: run.isIsolated ? 20 : .infinity)
                                .padding(.horizontal, 3)
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .padding(.bottom, footer - 8)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
                }
            }

            ForEach(closures.indices, id: \.self) { index in
                let lane = closures[index]
                WeekColumns(ranges: lane.map(\.columns)) {
                    ForEach(lane) { closure in
                        if let first = week.days[closure.columns.lowerBound],
                           let last = week.days[closure.columns.upperBound] {
                            SchoolClosureBand(closure: closure)
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(closure.title)
                                .accessibilityValue(closureAccessibilityValue(closure, from: first, through: last))
                                .accessibilityIdentifier("calendar-break-\(first.key)-\(last.key)-\(closure.id)")
                        }
                    }
                }
                .padding(.top, index == 0 ? max(4, 14 - footer) : 4)
            }
        }
        .padding(.bottom, !isStayStrip && week.id == month.weeks.last?.id ? (closures.isEmpty ? max(0, 8 - footer) : 8) :
                 (closures.isEmpty ? 0 : max(8, 23 - dayTopInset)))
    }

    @ViewBuilder private func rangeOutline(in week: CalendarMonth.Week, height: CGFloat) -> some View {
        let covered = week.days.indices.filter { column in week.days[column].map { eventIncludes($0.date) } == true }
        if let first = covered.first, let last = covered.last {
            WeekColumns(ranges: [first...last]) {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(selectionInk, lineWidth: contrast == .increased ? 3 : 2)
                    .padding(1)
                    .frame(height: height)
            }
        }
    }

    private func dateButtons(_ week: CalendarMonth.Week, font: Font, numberHeight: CGFloat, topInset: CGFloat, footer: CGFloat, dotCenter: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(week.days.indices, id: \.self) { column in
                if let entry = week.days[column] {
                    dayButton(entry, selection: selection(for: entry, column: column, in: week), font: font,
                              numberHeight: numberHeight, topInset: topInset, footer: footer, dotCenter: dotCenter)
                } else {
                    Color.clear.frame(minWidth: 0, maxWidth: .infinity)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    private func selection(for entry: CalendarMonth.Day, column: Int, in week: CalendarMonth.Week) -> CalendarDayCell.Selection {
        guard isSelected(entry) else { return .none }
        if rotation == .startDate { return .startDate(startDateInk) }
        guard rotation == nil, handoffChildrenSummary == nil else { return .none }
        guard showsCustody, entry.sharedBand != nil else { return .unbanded }
        func endsBand(at neighbor: Int) -> Bool {
            guard week.days.indices.contains(neighbor), let band = week.days[neighbor]?.sharedBand else { return true }
            return isStayStrip && band != entry.sharedBand
        }
        return .band(leading: endsBand(at: column - 1), trailing: endsBand(at: column + 1))
    }

    @ViewBuilder private func dayButton(_ entry: CalendarMonth.Day, selection: CalendarDayCell.Selection, font: Font, numberHeight: CGFloat,
                                        topInset: CGFloat, footer: CGFloat, dotCenter: CGFloat) -> some View {
        let selected = isSelected(entry)
        let included = eventIncludes(entry.date)
        let current = !compactRows && isToday(entry)
        let cell = CalendarDayCell(number: entry.number, font: font, numberHeight: numberHeight, topInset: topInset,
                                   todaySize: todaySize, todayLabel: current ? todayLabel : nil,
                                   isPast: isPast(entry) && !included, emphasized: isEventEndpoint(entry.date) || (rotation == .startDate && selected),
                                   selection: selection)
        .padding(.bottom, footer)
        .frame(maxHeight: .infinity, alignment: .bottom)
        .overlay(alignment: .bottom) {
            if showsDot(entry) {
                Circle().fill(CalendarDayCell.numeralInk(past: false, scheme: scheme, contrast: contrast)).frame(width: 4, height: 4)
                    .padding(.bottom, footer - dotCenter - 2)
            }
        }
        .contentShape(.rect)

        if isStayStrip || pageDisplay == .gridOnly {
            cell
        } else if let openDay {
            let button = Button { openDay(entry.date) } label: { cell }
                .buttonStyle(.plain)
                .accessibilityLabel(dateLabel(entry))
                .accessibilityAddTraits(selected || included ? .isSelected : [])
            if let eventSelection {
                button
                    .accessibilityIdentifier("event-range-day-" + entry.key)
                    .accessibilityValue(included ? "In event range" : "Outside event range")
                    .accessibilityHint(eventSelection.selectingStart ? "Set start date" : "Set end date")
            } else if handoffChildrenSummary != nil {
                button.accessibilityIdentifier("handoff-date-" + entry.key)
                    .accessibilityHint("Set proposed handoff date")
            } else if rotation == .startDate {
                button.accessibilityIdentifier("schedule-start-day-" + entry.key)
                    .accessibilityHint("Set start date")
            } else {
                button.accessibilityIdentifier("calendar-day-" + entry.key)
            }
        } else {
            cell.accessibilityElement(children: .ignore)
                .accessibilityLabel(dateLabel(entry))
                .accessibilityAddTraits(.isStaticText)
                .accessibilityIdentifier((rotation == .fullCycle ? "schedule-cycle-day-" : "schedule-preview-day-") + entry.key)
        }
    }

    private func showsDot(_ entry: CalendarMonth.Day) -> Bool {
        !isEditor && (entry.hasEventDot || (showsCustody && entry.nights.contains { $0.custody.initialPickup != nil }))
    }

    private func dateLabel(_ entry: CalendarMonth.Day) -> String {
        func ownerName(_ owner: String?) -> String {
            guard let owner else { return "Unscheduled" }
            return parents.first { $0.id == owner }?.name ?? "Parent"
        }
        func assignment(_ custody: DayCustody) -> String {
            if let prior = custody.holder, let incoming = custody.incoming, prior != incoming, let handoff = custody.handoff {
                let transition = custody.initialPickup == nil ? ", then " : ", then pickup with "
                return ownerName(prior) + " until " + day.clock(handoff, in: custody.timeZone) + transition + ownerName(incoming)
            }
            if let pickup = custody.initialPickup {
                return "Pickup at " + day.clock(pickup, in: custody.timeZone) + ", " + ownerName(custody.overnightOwner)
            }
            return ownerName(custody.overnightOwner)
        }
        var parts = [day.fullDate(entry.date)]
        if rotation != .preview && isToday(entry) { parts.append(todayLabel) }
        if rotation != nil {
            if let owner = entry.overnightOwner {
                parts.append(ownerName(owner))
            } else if let anchor = selectedDate, day.calendar.compare(entry.date, to: anchor, toGranularity: .day) == .orderedAscending {
                parts.append("Before start date")
            } else {
                parts.append("Unscheduled")
            }
            if isSelected(entry) { parts.append(rotation == .preview ? "First night of the rotation" : "Start date") }
            return parts.joined(separator: ", ")
        }
        if showsCustody {
            if entry.isSplitNight { parts.append("Split night") }
            else if entry.isMixedDay { parts.append("Split day") }
            let byAssignment = Dictionary(grouping: entry.nights) {
                handoffChildrenSummary != nil ? ownerName($0.custody.overnightOwner) : assignment($0.custody)
            }
            if byAssignment.count <= 1 {
                parts.append(byAssignment.keys.first ?? "Unscheduled")
            } else {
                for (label, nights) in byAssignment.sorted(by: { $0.key < $1.key }) {
                    parts.append(nights.map(\.name).joined(separator: ", ") + ", " + label)
                }
            }
        }
        if !isEditor {
            parts.append(contentsOf: entry.eventTitles)
            parts.append(contentsOf: entry.closureAnnouncements)
        }
        return parts.joined(separator: ", ")
    }

    private struct StayBand {
        let owner: String
        var halfColumns: ClosedRange<Int>
        var pastHalves: Int
    }

    @ViewBuilder private func custodyFill<S: Shape>(_ shape: S, sage: Bool, pastFraction: CGFloat, stroke: Bool,
                                                    edgeInset: CGFloat = 0) -> some View {
        if pastFraction == 0 || pastFraction == 1 {
            shape.fill(custodyInk(sage: sage, past: pastFraction == 1, stroke: stroke))
        } else {
            GeometryReader { geometry in
                let width = geometry.size.width
                let mutedWidth = min(width, max(0, (width + 2 * edgeInset) * pastFraction - edgeInset))
                HStack(spacing: 0) {
                    custodyInk(sage: sage, past: true, stroke: stroke)
                        .frame(width: mutedWidth)
                    custodyInk(sage: sage, past: false, stroke: stroke)
                }
                .clipShape(shape)
            }
        }
    }

    private func parentingBands(_ week: CalendarMonth.Week, height: CGFloat) -> some View {
        let filled = week.days.map { $0?.sharedBand != nil }
        // Only exposed ends of a continuous weekly band are rounded.
        func roundsLeading(_ half: Int) -> Bool {
            half.isMultiple(of: 2) && (half == 0 || !filled[half / 2 - 1])
        }
        func roundsTrailing(_ half: Int) -> Bool {
            !half.isMultiple(of: 2) && (half / 2 == filled.count - 1 || !filled[half / 2 + 1])
        }
        var bands = [StayBand]()
        for (column, entry) in week.days.enumerated() {
            guard let entry, let fill = entry.sharedBand else { continue }
            let past = isPast(entry) ? 1 : 0
            for (part, owner) in [fill.leadingOwner, fill.trailingOwner].enumerated() {
                let half = column * 2 + part
                if let last = bands.last, last.owner == owner, last.halfColumns.upperBound == half - 1 {
                    bands[bands.count - 1].halfColumns = last.halfColumns.lowerBound...half
                    bands[bands.count - 1].pastHalves += past
                } else {
                    bands.append(StayBand(owner: owner, halfColumns: half...half, pastHalves: past))
                }
            }
        }
        return WeekColumns(ranges: bands.map(\.halfColumns), columnCount: 14) {
            ForEach(bands, id: \.halfColumns.lowerBound) { band in
                let sage = parents.first { $0.id == band.owner }?.isSage ?? false
                let shape = CalendarDayCell.bandShape(height: height, leading: isStayStrip || roundsLeading(band.halfColumns.lowerBound),
                                      trailing: isStayStrip || roundsTrailing(band.halfColumns.upperBound))
                custodyFill(shape, sage: sage, pastFraction: CGFloat(band.pastHalves) / CGFloat(band.halfColumns.count), stroke: false)
                    .overlay { if differentiate && sage { CalendarStripes().clipShape(shape) } }
                    .frame(height: height)
            }
        }
        .overlay {
            if !compactRows { bandDividers(in: week, height: height) }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// A destination date shows the agreed overnight for each participating child.
    private func handoffBands(_ week: CalendarMonth.Week, height: CGFloat) -> some View {
        let columns = week.days.indices.filter { week.days[$0] != nil }
        return WeekColumns(ranges: columns.map { $0...$0 }) {
            ForEach(columns, id: \.self) { column in
                if let entry = week.days[column] {
                    let owners = Set(entry.nights.map { $0.custody.overnightOwner })
                    let ordered = parents.filter { owners.contains($0.id) }
                    let colors = ordered.map { custodyInk(sage: $0.isSage, past: isPast(entry), stroke: false) } +
                        (owners.contains(nil) ? [Color(uiColor: .systemGray4)] : [])
                    let shape = CalendarDayCell.bandShape(height: height, leading: column == columns.first,
                                          trailing: column == columns.last)
                    splitHandoffFill(colors: colors)
                        .clipShape(shape)
                        .overlay { if isSelected(entry) { shape.strokeBorder(selectionInk, lineWidth: selectionWidth) } }
                        .frame(height: height)
                }
            }
        }
        .overlay { bandDividers(in: week, height: height) }
        .accessibilityHidden(true).allowsHitTesting(false)
    }

    private func splitHandoffFill(colors: [Color]) -> some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(colors.first ?? Color(uiColor: .systemGray4)))
            guard colors.count > 1 else { return }
            for (index, offset) in stride(from: -size.height, through: size.width, by: 8).enumerated() {
                var stripe = Path()
                stripe.move(to: CGPoint(x: offset, y: size.height))
                stripe.addLine(to: CGPoint(x: offset + size.height, y: 0))
                context.stroke(stripe, with: .color(colors[index % colors.count]), lineWidth: 6)
            }
        }
    }

    private func bandDividers(in week: CalendarMonth.Week, height: CGFloat) -> some View {
        let columns = week.days.indices.dropFirst().filter { column in
            guard let left = week.days[column - 1], let right = week.days[column],
                  handoffChildrenSummary != nil || (left.sharedBand != nil && right.sharedBand != nil) else { return false }
            return !isSelected(left) && !isSelected(right)
        }
        let width = max(1, (displayScale * 0.5).rounded()) / displayScale
        return WeekColumns(ranges: columns.map { $0...$0 }) {
            ForEach(columns, id: \.self) { column in
                if let left = week.days[column - 1] {
                    let faint = precedesToday(left)
                    let opacity = contrast == .increased ? (faint ? 0.25 : 0.65) : (faint ? 0.12 : 0.48)
                    Rectangle()
                        .fill(Color.primary.opacity(opacity))
                        .frame(width: width, height: height / 3)
                        .padding(.leading, -width / 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: height)
                }
            }
        }
    }

    private func closureAccessibilityValue(_ closure: CalendarMonth.ClosureSegment, from first: CalendarMonth.Day,
                                           through last: CalendarMonth.Day) -> String {
        let dates = first.key == last.key ? day.shortDate(first.date) : day.shortDate(first.date) + " through " + day.shortDate(last.date)
        return [closure.affectedNames.formatted(.list(type: .and)), dates].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// Fit the full localized word to one calendar column, even at maximum Dynamic Type.
struct CalendarTodayMarker: View {
    let label: String
    let size: CGFloat

    static func label(in locale: Locale) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.dateTimeStyle = .named
        formatter.formattingContext = .beginningOfSentence
        return formatter.localizedString(from: DateComponents(day: 0))
    }

    var body: some View {
        let font = UIFont.systemFont(ofSize: size, weight: .semibold)
        let preferredWidth = (label as NSString).size(withAttributes: [.font: font]).width
        GeometryReader { geometry in
            let scale = min(1, max(1, geometry.size.width - 2) / max(1, preferredWidth))
            Text(label)
                .font(.system(size: size * scale, weight: .semibold))
                .fixedSize()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
    }
}

struct CalendarMonthHeader: View {
    let title: String
    let font: Font
    var arrowColor: Color = .secondary
    var identifier = "calendar-month-title"
    var pinsArrows = false
    let moveMonth: (Int) -> Void

    var body: some View {
        if pinsArrows {
            HStack(alignment: .top, spacing: 4) {
                monthHeading.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                monthArrows.fixedSize(horizontal: true, vertical: false)
            }
        } else {
            adaptiveHeader
        }
    }

    private var adaptiveHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
                monthHeading.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 2)
                monthArrows
            }
            VStack(alignment: .leading, spacing: 0) {
                monthHeading
                monthArrows.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    private var monthHeading: some View {
        Text(title)
            .font(font)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(identifier)
    }

    private var monthArrows: some View {
        HStack(spacing: 0) {
            monthArrow("Previous month", symbol: "chevron.left", offset: -1)
            monthArrow("Next month", symbol: "chevron.right", offset: 1)
        }
    }

    private func monthArrow(_ name: LocalizedStringKey, symbol: String, offset: Int) -> some View {
        Button { moveMonth(offset) } label: {
            Image(systemName: symbol)
                .font(.body.weight(.medium))
                .foregroundStyle(arrowColor)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }
}

struct CalendarWeekdayHeadings: View {
    let day: FamilyDay
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .caption) private var weekdaySize: CGFloat = 12

    @ViewBuilder var body: some View {
        if typeSize.isAccessibilitySize {
            GeometryReader { geometry in
                let cell = geometry.size.width / 7
                let font = Font.system(size: min(weekdaySize, max(10, floor((cell - 8) / 2.15))))
                weekdayLabels(font).frame(maxHeight: .infinity)
            }
            .frame(height: min(34, ceil(weekdaySize * 1.3)))
        } else {
            weekdayLabels(.caption)
        }
    }

    private func weekdayLabels(_ font: Font) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(day.calendar.shortWeekdaySymbols.enumerated()), id: \.offset) { _, weekday in
                Text(weekday)
                    .font(font)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .padding(.horizontal, typeSize.isAccessibilitySize ? 3 : 0)
                    .frame(minWidth: 0, maxWidth: .infinity)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct SchoolClosureBand: View {
    let closure: CalendarMonth.ClosureSegment

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .caption) private var minimumHeight: CGFloat = 19

    var body: some View {
        Group {
            if closure.showsSubset {
                subsetLabel
            } else {
                Text(closure.title)
                    .lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.primary)
        .padding(.horizontal, 4)
        .padding(.vertical, typeSize.isAccessibilitySize ? 4 : 2)
        .frame(maxWidth: .infinity, minHeight: minimumHeight)
        .background(CalendarMonthColors.range(scheme: scheme),
                    in: .rect(cornerRadius: 12))
    }

    private var subsetLabel: some View {
        let names = closure.affectedNames.formatted(.list(type: .and, width: .short))
        let count = "\(closure.affectedNames.count) of \(closure.familyChildCount)"
        let fraction = "\(closure.affectedNames.count)/\(closure.familyChildCount)"
        return ViewThatFits(in: .horizontal) {
            Text("\(closure.title) · \(names)").fixedSize()
            Text("\(closure.title) · \(count)").fixedSize()
            // Offer a truncated title only when a recognizable prefix and the entire count fit.
            // The overlay receives the actual width of this week's segment for native tail truncation.
            Text("\(closure.title.prefix(3))… · \(count)").fixedSize()
                .hidden()
                .frame(maxWidth: .infinity)
                .overlay {
                    HStack(spacing: 0) {
                        Text(closure.title).lineLimit(1)
                        Text(" · " + count).fixedSize()
                    }
                }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 2) {
                    Image(systemName: "graduationcap")
                    Text(fraction)
                }
                .fixedSize()
                VStack(spacing: 0) {
                    Image(systemName: "graduationcap")
                    Text(fraction).lineLimit(1).minimumScaleFactor(0.7)
                }
            }
        }
    }
}

// Each child occupies its inclusive Sunday-based range, independent of its text width.
struct WeekColumns: Layout {
    let ranges: [ClosedRange<Int>]
    var columnCount = 7

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 7 * 44
        let columnWidth = width / CGFloat(columnCount)
        let height = zip(subviews, ranges).map { view, range in
            view.sizeThatFits(ProposedViewSize(width: columnWidth * CGFloat(range.count), height: nil)).height
        }.max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let columnWidth = bounds.width / CGFloat(columnCount)
        for (view, range) in zip(subviews, ranges) {
            let origin = CGPoint(x: bounds.minX + columnWidth * CGFloat(range.lowerBound), y: bounds.minY)
            view.place(at: origin, anchor: .topLeading,
                       proposal: ProposedViewSize(width: columnWidth * CGFloat(range.count), height: bounds.height))
        }
    }
}

struct CalendarStripes: View {
    var body: some View {
        Canvas { context, size in
            var pattern = Path()
            for x in stride(from: -size.height, through: size.width, by: 7) {
                pattern.move(to: CGPoint(x: x, y: size.height))
                pattern.addLine(to: CGPoint(x: x + size.height, y: 0))
            }
            context.stroke(pattern, with: .color(.primary.opacity(0.21)), lineWidth: 1)
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}
