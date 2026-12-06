import SwiftUI

/// An occurrence can appear on multiple days in the same agenda.
struct CalendarWeekEventAnchor: Hashable {
    let dateKey: String
    let occurrenceID: String
}

/// The date strip and agenda share one projection of confirmed nights and calendar records.
struct CalendarWeekView<Notices: View>: View {
    // Explicit swap destinations use the same day keys as the agenda.
    private struct AgendaAnchor: Hashable {
        let key: String
    }

    let week: CalendarWeek
    let day: FamilyDay
    let today: Date
    let parents: [CalendarMonthParent]
    let selectedKey: String
    let swapDestinationRevision: Int
    @Binding var eventToReveal: CalendarWeekEventAnchor?
    let paging: CalendarWeekPagingActions
    let goToToday: () -> Void
    let openDay: (String) -> Void
    let openEvent: (String, CalendarOccurrence) -> Void
    let openHandoff: (String, ScheduledHandoff) -> Void

    @ViewBuilder let notices: () -> Notices

    @Environment(\.dynamicTypeSize) private var typeSize
    private let agendaInset: CGFloat = 15

    var body: some View {
        GeometryReader { available in
            ScrollViewReader { proxy in
                // Let a tall header scroll away together with the agenda on compact displays.
                let scrollHeader = typeSize.isAccessibilitySize || available.size.height < 340
                VStack(spacing: 0) {
                    if !scrollHeader {
                        strip
                    }
                    ScrollView {
                        VStack(spacing: 0) {
                            if scrollHeader {
                                strip
                            }
                            notices()
                                .frame(maxWidth: .infinity, alignment: .leading)
                            ForEach(week.days) { entry in
                                agendaDay(entry)
                            }
                        }
                    }
                    .accessibilityIdentifier("week-agenda")
                    .id(week.start)
                    .onChange(of: swapDestinationRevision) {
                        proxy.scrollTo(AgendaAnchor(key: selectedKey), anchor: .top)
                    }
                    .task(id: eventToReveal) {
                        guard let target = eventToReveal else { return }
                        proxy.scrollTo(target, anchor: .center)
                        eventToReveal = nil
                    }
                    // Keep scrolling agenda text above the system tab bar's glass surface.
                    .clipped()
                }
            }
        }
    }

    private var strip: some View {
        CalendarWeekStrip(week: week, day: day, today: today, parents: parents, selectedKey: selectedKey,
                          selectDate: openDay, paging: paging, goToToday: goToToday, presentation: .calendar)
            .padding(.bottom, 4)
    }

    private func agendaDay(_ entry: CalendarWeek.Day) -> some View {
        CalendarWeekAgendaDay(entry: entry, week: week, day: day, parents: parents, openDay: openDay,
                              openEvent: openEvent, openHandoff: openHandoff)
            .padding(.horizontal, agendaInset)
            .id(AgendaAnchor(key: entry.key))
    }
}

enum CalendarWeekPresentation {
    case calendar
    case stayDetails
    case placeholder
}

struct CalendarWeekStrip: View {
    let week: CalendarWeek
    let day: FamilyDay
    let today: Date
    let parents: [CalendarMonthParent]
    let selectedKey: String
    let selectDate: (String) -> Void
    let paging: CalendarWeekPagingActions
    let goToToday: () -> Void
    let presentation: CalendarWeekPresentation

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale
    @ScaledMetric(relativeTo: .title3) private var minimumDateColumn: CGFloat = 184
    private var cornerRadius: CGFloat { presentation == .calendar ? 0 : 18 }
    private var contentInset: CGFloat {
        presentation == .placeholder ? 12 : CalendarScreen.surfaceInset
    }
    private var todayKey: String { day.key(today) }
    private var paper: Color { CalendarMonthColors.card(scheme: scheme, contrast: contrast) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.leading, presentation == .placeholder ? 19 : contentInset)
                .padding(.trailing, presentation == .placeholder ? 4 : contentInset)
            // The live destination reserves its final height immediately. Each
            // printed sheet can extend over the agenda without moving its rows.
            page(week, selection: selectedKey)
                .fixedSize(horizontal: false, vertical: true)
                // The overlay tracks the surface, including the margins around the printed dates.
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .mask { Rectangle().opacity(paging.turn == nil ? 1 : 0) }
                .overlay(alignment: .topLeading) {
                    if let turn = paging.turn {
                        CalendarTurningPages(turn: turn, paper: paper, bottomCornerRadius: cornerRadius, isWeek: true) { sheet in
                            page(sheet.content, selection: presentation == .stayDetails ? selectedKey : sheet.selection.map(day.key) ?? selectedKey,
                                 isDecorative: true)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
        }
        .background(paper, in: .rect(cornerRadius: cornerRadius, style: .circular))
        .zIndex(paging.turn == nil ? 0 : 1)
    }

    private func page(_ displayed: CalendarWeek, selection: String, isDecorative: Bool = false) -> some View {
        CalendarWeekPage(week: displayed, day: day, today: today, parents: parents, selectedKey: selection,
                         isDecorative: isDecorative, presentation: presentation,
                         selectDate: { key in
                             paging.cancel()
                             selectDate(key)
                         })
            .padding(.horizontal, contentInset)
            .padding(.top, 15)
            .padding(.bottom, 13)
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            if !typeSize.isAccessibilitySize {
                HStack(alignment: .top, spacing: 8) {
                    // Test the available column width independently of the displayed dates.
                    dateBlock
                        .padding(.top, 8)
                        .frame(minWidth: minimumDateColumn, idealWidth: minimumDateColumn,
                               maxWidth: .infinity, alignment: .leading)
                    navigation
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                navigation.frame(maxWidth: .infinity, alignment: .trailing)
                dateBlock
            }
        }
    }

    private var dateBlock: some View {
        let heading = week.heading(in: locale)
        return VStack(alignment: .leading, spacing: 2) {
            Text(heading.dates).font(.title3.weight(.bold))
            Text(heading.years).font(.footnote).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(heading.accessibilityLabel)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("week-title")
    }

    private var navigation: some View {
        HStack(spacing: 0) {
            let todayButton = Button {
                paging.cancel()
                goToToday()
            } label: {
                Text("Today")
                    .font(.subheadline.weight(.semibold))
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(.rect)
            }
            if week.days.contains(where: { $0.key == todayKey }) {
                todayButton.hidden()
            } else {
                todayButton.accessibilityIdentifier("week-today")
            }
            arrow("Previous week", symbol: "chevron.left", offset: -1, id: "week-previous")
            arrow("Next week", symbol: "chevron.right", offset: 1, id: "week-next")
        }
        .fixedSize()
    }

    private func arrow(_ label: LocalizedStringKey, symbol: String, offset: Int, id: String) -> some View {
        Button { paging.move(offset) } label: {
            Image(systemName: symbol)
                .font(.body)
                .foregroundStyle(.tint)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .accessibilityLabel(Text(label))
        .accessibilityIdentifier(id)
    }
}

struct CalendarWeekSwatch: View {
    let parent: CalendarMonthParent?
    let size: CGFloat
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate

    var body: some View {
        Group {
            if let parent {
                CalendarMonthParent.color(scheme: scheme, sage: parent.isSage, swatch: true)
                    .overlay { if differentiate && parent.isSage { CalendarStripes() } }
                    .clipShape(.rect(cornerRadius: 3))
            } else {
                RoundedRectangle(cornerRadius: 3).strokeBorder(.secondary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
