import SwiftUI

/// A split stay always has one active child, using Calendar's existing ID-based picker.
struct StayChildSelector: View {
    let children: [CustodySetupChild]
    @Binding var selection: String

    var body: some View {
        CalendarChildPicker(children: children, selection: Binding(get: { [selection] }, set: { ids in
            if let id = ids.first { selection = id }
        }), includesAllChildren: false)
    }
}

struct CalendarStayDetails: View {
    let preview: FamilyStayPreview
    let viewedOn: Date
    let parents: [CalendarMonthParent]
    let deviceCycles: [String: CustodyCycle]
    let pending: [FamilyRecord]
    let close: () -> Void
    let adjust: () -> Void
    let openRequest: (String) -> Void
    let contentHeight: (CGFloat) -> Void
    var backTitle: LocalizedStringKey = "Day"
    var backToOrigin: (() -> Void)?
    var childSelector: StayChildSelector?

    @State private var bodyHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var back
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale

    private var supportingInk: Color {
        contrast == .increased ? .primary : FamilySetupPalette(scheme: scheme, contrast: contrast).secondaryInk
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if let childSelector { childSelector }
                    CalendarStayOverview(preview: preview, viewedOn: viewedOn, parents: parents,
                                         presentation: .standalone(deviceCycles: deviceCycles))
                    if !otherPickups.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Handoffs").font(.headline).accessibilityAddTraits(.isHeader)
                            ForEach(otherPickups, id: \.arrangement) { pickup in
                                pickupRow(pickup)
                            }
                        }
                    }
                    ForEach(pending) { record in
                        ScheduleRequestRow(record: record, context: .stay, distinguishesRequests: pending.count > 1, open: openRequest)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 22)
                .padding(.top, 12)
                .padding(.bottom, 16)
                .onCalendarSheetHeightChange { bodyHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .accessibilityIdentifier("calendar-stay-content")
            if store.role == "parent" {
                adjustButton
                    .padding(.horizontal, 22)
                    .padding(.top, 20)
                    .padding(.bottom, 12)
                    .onCalendarSheetHeightChange { footerHeight = $0 }
                    .confirmationActionBar()
            }
        }
        .onChange(of: bodyHeight + footerHeight) { _, height in
            if bodyHeight > 0 && (store.role != "parent" || footerHeight > 0) { contentHeight(height) }
        }
        .navigationTitle("Stay details")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                CalendarSheetBackButton(backTitle, action: backToOrigin ?? { back() })
                    .accessibilityIdentifier("calendar-stay-back")
            }
            .withoutSharedToolbarBackground()
            ToolbarItem(placement: .topBarTrailing) {
                CalendarSheetCloseButton(action: close)
                    .accessibilityIdentifier("calendar-stay-close")
            }
            .withoutSharedToolbarBackground()
        }
        .modalSheetPage()
        .toolbarBackground(ModalSheetColors.surface, for: .navigationBar)
        .toolbarBackground(typeSize.isAccessibilitySize ? .visible : .hidden, for: .navigationBar)
    }

    private func nameList(_ children: [CustodySetupChild]) -> String {
        children.map(\.firstName).formatted(.list(type: .and).locale(locale))
    }

    // Retain specifically recorded pickups inside this stay. Its outgoing
    // transfer is already described alongside the following stay.
    private var otherPickups: [StayTransportLine] {
        let current = preview.current
        let last = current.days.key(current.stay.end ?? viewedOn)
        let pickups = current.pickups.filter { pickup in
            let key = FamilyDay(zone: pickup.sourceZone).key(pickup.pickup.time)
            guard key <= last else { return false }
            guard let record = pickup.agreement else {
                // Device-only first-day pickup is an explicit appointment on the anchor.
                return key == current.days.key(current.stay.start) && pickup.hasRecordedTime
            }
            if record.payload["type"] == "pickup" || record.payload["type"] == "handoff" { return true }
            guard let cycle = CustodyCycle.decode(record.payload) else { return false }
            return cycle.anchor == key && cycle.initialPickupMinute != nil
        }
        // Separate cycle agreements may record the same appointment for siblings.
        // One displayed line represents everyone with identical transport terms.
        return pickups.map(StayTransportLine.init(pickup:)).reduce(into: []) { lines, pickup in
            if let index = lines.firstIndex(where: { $0.arrangement == pickup.arrangement }) {
                lines[index].childIDs.append(contentsOf: pickup.childIDs)
            } else {
                lines.append(pickup)
            }
        }
    }

    @ViewBuilder private func pickupRow(_ pickup: StayTransportLine) -> some View {
        let children = preview.current.children.filter { pickup.childIDs.contains($0.id) }
        let subject = children.count < preview.current.children.count ? nameList(children) : nil
        let text = pickup.text(day: preview.current.days, now: DevelopmentFixture.calendarNow, locale: locale, children: subject) {
            CalendarMonthParent.name(for: $0, in: parents, agreement: preview.current.stay.agreement, store: store)
        }
        if case .handoff(let key, _, _, _, _) = pickup.arrangement {
            Text(text).font(.body).foregroundStyle(supportingInk)
                .accessibilityIdentifier("stay-pickup-" + key)
        }
    }

    private var adjustButton: some View {
        Button("Adjust schedule", action: adjust)
            .buttonStyle(PrimaryAction())
            .accessibilityIdentifier("calendar-stay-adjust")
    }

}

/// Both routes summarize the same confirmed stay and following handoff.
struct CalendarStayOverview: View {
    enum Presentation {
        case standalone(deviceCycles: [String: CustodyCycle])
        case day(showsChildren: Bool, adjust: (() -> Void)?)
    }

    let preview: FamilyStayPreview
    let viewedOn: Date
    let parents: [CalendarMonthParent]
    let presentation: Presentation

    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale
    @ScaledMetric(relativeTo: .title2) private var baseTitleSize: CGFloat = 22

    private var summary: FamilyCustodyStay { preview.current }
    private var supportingInk: Color {
        contrast == .increased ? .primary : FamilySetupPalette(scheme: scheme, contrast: contrast).secondaryInk
    }

    var body: some View {
        switch presentation {
        case .standalone(let deviceCycles):
            VStack(alignment: .leading, spacing: 22) {
                heading(font: standaloneTitleFont, detailFont: .body)
                VStack(alignment: .leading, spacing: 8) {
                    StayWeekCalendar(focusedKey: summary.days.key(viewedOn), children: summary.children,
                                     deviceCycles: deviceCycles, parents: parents)
                    if let gapDescription {
                        Text(gapDescription).font(.footnote).foregroundStyle(supportingInk)
                    }
                }
                followingStay
            }
        case .day(let showsChildren, let adjust):
            VStack(alignment: .leading, spacing: 0) {
                dayStayRow(summary.stay, following: false, showsChildren: showsChildren)
                    .padding(.horizontal, 16)
                    .padding(.top, 15)
                    .padding(.bottom, 12)
                dateStrip(selection: viewedOn)
                    .padding(.horizontal, 13)
                if let next = preview.next {
                    dayStayRow(next, following: true, showsChildren: false)
                        .padding(.horizontal, 16)
                        .padding(.top, 10)
                    DayDetailsPickupRows(preview: preview, next: next, parents: parents)
                        .padding(.horizontal, 13)
                        .padding(.top, 9)
                        .padding(.bottom, 14)
                } else {
                    noNextStay.padding(.horizontal, 16).padding(.vertical, 14)
                }
                if let adjust {
                    Divider().padding(.horizontal, 13)
                    Button(action: adjust) {
                        HStack(spacing: 8) {
                            Text("Adjust schedule").font(.body.weight(.medium)).foregroundStyle(.tint)
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.forward")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Adjust schedule, With \(caregiverName)")
                    .accessibilityValue(childNames)
                    .accessibilityIdentifier("calendar-day-adjust-" + summary.firstChildID)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ModalSheetColors.card, in: .rect(cornerRadius: 16))
        }
    }

    private var standaloneTitleFont: Font {
        if #available(iOS 26.0, *) { return .title2.bold().scaled(by: 1.18) }
        return .system(size: baseTitleSize * 1.18, weight: .bold)
    }

    private var caregiverName: String {
        CalendarMonthParent.name(for: summary.stay.parentID, in: parents, agreement: summary.stay.agreement, store: store)
    }

    private var childNames: String {
        let names: [String]
        switch presentation {
        case .standalone:
            names = summary.children.map(\.firstName)
        case .day:
            let roster = store.children.map(CustodySetupChild.init)
            names = summary.children.map { $0.pickerName(in: roster) }
        }
        return names.formatted(.list(type: .and).locale(locale))
    }

    private func title(for stay: CustodyStay, caregiver: String) -> String {
        guard let count = duration(for: stay) else {
            return String(localized: "Ongoing stay with \(caregiver)", locale: locale)
        }
        if count == 1 { return String(localized: "1 night with \(caregiver)", locale: locale) }
        return String(localized: "\(count) nights with \(caregiver)", locale: locale)
    }
    private var stayTitle: String { title(for: summary.stay, caregiver: caregiverName) }

    private func caregiver(for stay: CustodyStay) -> String {
        CalendarMonthParent.name(for: stay.parentID, in: parents, agreement: stay.agreement, store: store)
    }

    private func duration(for stay: CustodyStay) -> Int? {
        guard let end = stay.end,
              let days = summary.days.calendar.dateComponents([.day], from: stay.start, to: end).day else { return nil }
        return days + 1
    }

    private func dayStayRow(_ stay: CustodyStay, following: Bool, showsChildren: Bool) -> some View {
        let name = caregiver(for: stay)
        let title = following ? String(localized: "With \(name) next", locale: locale) : String(localized: "With \(name)", locale: locale)
        let durationText = duration(for: stay).map { count in
            count == 1 ? String(localized: "1 night", locale: locale) : String(localized: "\(count) nights", locale: locale)
        }
        let context = showsChildren && !childNames.isEmpty ? String(localized: "For \(childNames)", locale: locale) : ""
        let heading = Text(title).font(.headline)
        let durationLabel = Text(durationText ?? String(localized: "End date not set", locale: locale))
            .font(.subheadline).foregroundStyle(supportingInk)
        return CaregiverAvatarRow(personID: stay.parentID, name: name, size: .compact) {
            VStack(alignment: .leading, spacing: 3) {
                ViewThatFits(in: .horizontal) {
                    if !typeSize.isAccessibilitySize {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            heading.fixedSize()
                            Spacer(minLength: 0)
                            durationLabel.fixedSize()
                        }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        heading
                        durationLabel
                    }
                }
                if !context.isEmpty { Text(context).font(.subheadline).foregroundStyle(supportingInk) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, durationText ?? String(localized: "End date not set", locale: locale)].joined(separator: ", "))
        .accessibilityValue(context)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier(following ? "calendar-stay-next" : "calendar-stay-child")
    }

    private var gapDescription: String? {
        guard let end = summary.stay.end, let next = preview.next else { return nil }
        let day = summary.days
        let first = day.adding(1, to: end)
        let last = day.adding(-1, to: next.start)
        guard first <= last else { return nil }
        var format = Date.IntervalFormatStyle(locale: locale, calendar: day.calendar, timeZone: day.calendar.timeZone)
            .month(.abbreviated).day()
        let sameYear = day.calendar.isDate(first, equalTo: last, toGranularity: .year)
        if !sameYear { format = format.year() }
        let range = first == last ? day.format(first, style: .dateTime.month(.abbreviated).day().locale(locale)) : format.format(first..<last)
        return String(localized: "\(range) · No overnight assigned", locale: locale)
    }

    @ViewBuilder private var followingStay: some View {
        if let next = preview.next {
            let person = caregiver(for: next)
            let now = DevelopmentFixture.calendarNow
            let nextTitle: String = {
                if next.end == nil { return String(localized: "Next stay with \(person)", locale: locale) }
                let nights = title(for: next, caregiver: person)
                if summary.days.key(next.start) < summary.days.key(now) {
                    return String(localized: "Following stay · \(nights)", locale: locale)
                }
                return String(localized: "Next · \(nights)", locale: locale)
            }()
            CaregiverAvatarRow(personID: next.parentID, name: person, size: .primary,
                              alignment: typeSize.isAccessibilitySize ? .top : .center) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(nextTitle).font(.headline)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("calendar-stay-next")
                    ForEach(preview.transportation.indices, id: \.self) { index in
                        if index > 0 { Divider().padding(.vertical, 2) }
                        let line = preview.transportation[index]
                        let children = summary.children.filter { line.childIDs.contains($0.id) }
                        let subject = children.count == summary.children.count ? nil : children.map(\.firstName).formatted(.list(type: .and).locale(locale))
                        let text = line.text(day: summary.days, now: now, locale: locale, children: subject) {
                            CalendarMonthParent.name(for: $0, in: parents, agreement: next.agreement, store: store)
                        }
                        let detail = Text(next.end == nil && index == 0 ? String(localized: "\(text) · End date not set", locale: locale) : text)
                            .font(.subheadline).foregroundStyle(supportingInk)
                        switch line.arrangement {
                        case .handoff(let key, _, _, _, _):
                            detail.accessibilityIdentifier("stay-pickup-" + key)
                        case .starts:
                            detail
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            noNextStay
        }
    }

    private var noNextStay: some View {
        Text("No next stay scheduled")
            .font(.subheadline).foregroundStyle(supportingInk)
            .accessibilityIdentifier("calendar-stay-next")
    }

    private func heading(font: Font, detailFont: Font) -> some View {
        let children = childNames.isEmpty ? "" : String(localized: "For \(childNames)", locale: locale)
        return CaregiverAvatarRow(personID: summary.stay.parentID, name: caregiverName, size: .primary,
                                 alignment: typeSize.isAccessibilitySize ? .top : .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text(stayTitle).font(font)
                if !children.isEmpty { Text(children).font(detailFont).foregroundStyle(supportingInk) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isHeader)
        .accessibilityLabel(stayTitle)
        .accessibilityValue(children)
        .accessibilityIdentifier("calendar-stay-child")
    }

    private func dateStrip(selection: Date) -> some View {
        let civil = summary.days
        let window = CalendarMonth(stay: summary, following: preview.next, viewedOn: selection, viewedWeekOnly: true)
        let start = window.weeks[0].id
        let period = CalendarWeek.heading(from: start, through: civil.adding(6, to: start), calendar: civil.calendar, locale: locale)
        let date = civil.format(selection, style: .dateTime.weekday(.wide).month(.wide).day().year().locale(locale))
        let selectedDescription = String(localized: "Selected date: \(date)", locale: locale)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(period.dates).font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                Text(period.years).font(.footnote).foregroundStyle(supportingInk)
            }
            CalendarMonthCard(month: window, day: civil, today: summary.stay.start, parents: parents,
                              selectedDate: selection, showsCustody: true, isStayStrip: true)
            if let gapDescription {
                Text(gapDescription).font(.footnote).foregroundStyle(supportingInk)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(ModalSheetColors.card, in: .rect(cornerRadius: 14))
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityLabel(overnightSummary(for: summary.stay, caregiver: caregiverName))
        .accessibilityValue([selectedDescription, gapDescription, preview.next.map {
            overnightSummary(for: $0, caregiver: caregiver(for: $0))
        }].compactMap { $0 }.joined(separator: ". "))
        .accessibilityIdentifier("calendar-stay-dates")
    }

    private func overnightSummary(for stay: CustodyStay, caregiver: String) -> String {
        let civil = summary.days
        let start = stay.start
        let stayTitle = title(for: stay, caregiver: caregiver)
        let weekday: Date.FormatStyle = .dateTime.weekday(.wide).month(.wide).day().locale(locale)
        guard let end = stay.end else {
            let first = civil.format(start, style: weekday.year())
            return String(localized: "\(stayTitle), starting \(first)", locale: locale)
        }
        let last = civil.format(end, style: weekday.year())
        guard !civil.calendar.isDate(start, inSameDayAs: end) else {
            return String(localized: "\(stayTitle), \(last)", locale: locale)
        }
        let sameYear = civil.calendar.isDate(start, equalTo: end, toGranularity: .year)
        let first = civil.format(start, style: sameYear ? weekday : weekday.year())
        return String(localized: "\(stayTitle), \(first) through \(last)", locale: locale)
    }
}

/// Browsing in Stay Details changes only the strip. The summaries and
/// adjustment action continue to describe the stay the parent opened.
private struct StayWeekCalendar: View {
    let focusedKey: String
    let children: [CustodySetupChild]
    let deviceCycles: [String: CustodyCycle]
    let parents: [CalendarMonthParent]
    @Environment(AppStore.self) private var store
    @State private var weekKey: String?
    @State private var selection: String?
    @State private var today = DevelopmentFixture.calendarNow

    var body: some View {
        let day = FamilyDay(zone: store.familyZone)
        let scheduleDay = day.custodyDisplayCalendar(for: children.map(\.id)) { deviceCycles[$0] }
        let displayedToday = day.dateMatching(today, in: scheduleDay)
        let date = day.date(weekKey ?? focusedKey) ?? displayedToday
        CalendarWeekPager(date: date, day: day, project: { displayed in
            CalendarWeek(containing: displayed, day: day, children: children,
                         familyChildren: store.children.map(CustodySetupChild.init), records: store.records,
                         filter: "Custody", timeline: CustodyTimeline(records: store.records, zone: store.familyZone),
                         deviceCycles: deviceCycles, includesAgenda: false)
        }, navigate: { weekKey = day.key($0) }) { week, paging in
            CalendarWeekStrip(week: week, day: day, today: displayedToday, parents: parents,
                              selectedKey: selection ?? focusedKey, selectDate: select, paging: paging,
                              goToToday: { select(day.key(displayedToday)) }, presentation: .stayDetails)
                .onChange(of: children.map(\.id)) { paging.cancel() }
        }
        .refreshCalendarDate($today, in: scheduleDay.calendar)
        .onChange(of: focusedKey) {
            weekKey = nil
            selection = nil
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("calendar-stay-dates")
    }

    private func select(_ key: String) {
        selection = key
        weekKey = key
    }
}
