import SwiftUI

/// Today's household, this week's confirmed nights, and each child's next custody exchange.
struct HomeCustodyCard: View {
    let snapshot: HomeSnapshot
    let now: Date
    let compact: Bool

    @Environment(AppStore.self) private var store
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var textScale: CGFloat = 1
    @State private var weekExpanded = false

    private var splitWeek: Bool { snapshot.weekStrips.count > 1 }
    private var stacksStripLabels: Bool { typeSize.isAccessibilitySize && splitWeek }
    private var nameColumn: CGFloat { compact ? 54 : 64 }
    private var dividerColor: Color { Color(uiColor: .separator) }
    private var rule: some View {
        Rectangle().fill(dividerColor).frame(height: 1).accessibilityHidden(true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if snapshot.children.isEmpty {
                Text("No custody scheduled").font(.headline).padding(.bottom, 12)
            } else {
                currentGroups
                rule.padding(.top, 16)
                if !snapshot.previewPickups.isEmpty {
                    pickupSection(snapshot.previewPickups, isPreview: true)
                        .padding(.top, 14)
                    rule.padding(.top, 12)
                }
                weekDisclosure
                if weekExpanded {
                    weekContent
                        .padding(.top, 11)
                        .padding(.bottom, 12)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 4)
        .background(CalendarMonthColors.card(scheme: scheme, contrast: contrast), in: .rect(cornerRadius: 17))
        .overlay { RoundedRectangle(cornerRadius: 17).strokeBorder(dividerColor, lineWidth: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home-custody-card")
    }

    private var weekDisclosure: some View {
        let quiet = snapshot.previewPickups.isEmpty
        let status = Text("No pickups in the next 24 hours")
        let action = weekExpanded ? Text("Hide week") : Text("Show week")
        let palette = FamilySetupPalette(scheme: scheme, contrast: contrast)
        return Button {
            weekExpanded.toggle()
        } label: {
            HStack(spacing: 8) {
                if quiet {
                    status.foregroundStyle(contrast == .increased ? palette.ink : palette.secondaryInk)
                    Spacer(minLength: 0)
                }
                action
                if !quiet { Spacer(minLength: 0) }
                Image(systemName: weekExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 13 * textScale, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .font(.system(size: 15 * textScale))
            .foregroundStyle(.tint)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(quiet ? Text("\(status), \(action)") : action)
        .accessibilityValue(weekExpanded ? Text("Expanded") : Text("Collapsed"))
        .accessibilityIdentifier("home-week-disclosure")
    }

    private var weekContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            weekTitle
            dayHeadings.padding(.top, 13)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(snapshot.weekStrips) { strip in
                    stripRow(strip)
                }
            }
            .padding(.top, 4)
            rule.padding(.top, 12)
            legend.frame(minHeight: 38)
            rule
            if !snapshot.laterPickups.isEmpty {
                pickupSection(snapshot.laterPickups, isPreview: false)
                    .padding(.top, 15)
            }
        }
    }

    private func pickupSection(_ pickups: [HomeCustodyPickup], isPreview: Bool) -> some View {
        let heading: LocalizedStringKey = pickups.count == 1 ? "Next pickup" : "Next pickups"
        return VStack(alignment: .leading, spacing: 13) {
            Text(heading)
                .font(.system(size: 17 * textScale, weight: .bold))
                .frame(minHeight: 21 * textScale)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(isPreview ? "home-today-pickup-heading" : "home-later-pickup-heading")
            VStack(alignment: .leading, spacing: 12) {
                ForEach(pickups) { pickup in
                    pickupRow(pickup, isPreview: isPreview)
                }
            }
        }
    }

    @ViewBuilder private var currentGroups: some View {
        if typeSize.isAccessibilitySize || snapshot.currentGroups.count > 2 {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(snapshot.currentGroups) { group in groupHeader(group) }
            }
        } else {
            HStack(alignment: .top, spacing: 0) {
                ForEach(snapshot.currentGroups) { group in
                    let first = group.id == snapshot.currentGroups.first?.id
                    groupHeader(group)
                        .padding(.leading, first ? 0 : (compact ? 11 : 17))
                        .padding(.trailing, first && snapshot.currentGroups.count > 1 ? 12 : 0)
                        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .overlay(alignment: .leading) {
                            if !first {
                                Rectangle().fill(dividerColor).frame(width: 1).accessibilityHidden(true)
                            }
                        }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func groupHeader(_ group: CalendarWeek.OwnerGroup) -> some View {
        let parent = group.caregiver(in: snapshot.parents)
        let name = caregiverName(group.ownerID)
        let heading = group.ownerID == nil ? String(localized: "No custody scheduled", locale: locale)
            : String(localized: "With \(name)", locale: locale)
        let children = homeGivenNames(group.names, locale: locale)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: ParentAvatar.Size.small.gap) {
                if let id = group.ownerID {
                    ParentAvatar(name: name, color: parent.map {
                        CalendarMonthParent.color(scheme: scheme, sage: $0.isSage, swatch: true)
                    } ?? .secondary, photo: store.parentPhoto(for: parent?.id ?? id), size: .small)
                }
                Text(heading)
                    .font(.system(size: 14 * textScale, weight: .semibold))
                    .foregroundStyle(Color.primary.opacity(contrast == .increased ? 1 : 0.82))
            }
            Text(children)
                .font(.system(size: 20 * textScale, weight: .bold))
                .frame(minHeight: 24 * textScale)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(heading), \(children)")
        .accessibilityIdentifier("home-custody-group-" + (group.childIDs.first ?? ""))
    }

    private var weekTitle: some View {
        let heading = snapshot.week.heading(in: locale)
        return VStack(alignment: .leading, spacing: 2) {
            Text(heading.dates).font(.system(size: 20 * textScale, weight: .bold))
                .frame(minHeight: 24 * textScale)
            Text(heading.years).font(.system(size: 12 * textScale)).foregroundStyle(.secondary)
                .frame(minHeight: 16 * textScale)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(heading.accessibilityLabel)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("home-custody-week-title")
    }

    private var dayHeadings: some View {
        HStack(spacing: 0) {
            ForEach(snapshot.week.days) { day in
                VStack(spacing: 0) {
                    let style = Date.FormatStyle.dateTime.weekday(typeSize.isAccessibilitySize ? .narrow : .abbreviated)
                    Text(snapshot.day.format(day.date, style: style.locale(locale)))
                        .font(.system(size: 11 * textScale))
                        .foregroundStyle(.secondary)
                        .frame(minHeight: 14 * textScale)
                    Color.clear
                        .frame(height: 13 * textScale)
                        .overlay {
                            if snapshot.day.calendar.isDate(day.date, inSameDayAs: now) {
                                // Only today uses this caption lane. At large sizes the label can
                                // use a neighbor's empty space without moving the date columns.
                                let label = Text(CalendarTodayMarker.label(in: locale))
                                    .font(.system(size: 10.5 * textScale, weight: .bold)).fixedSize()
                                ViewThatFits(in: .horizontal) {
                                    label
                                    Color.clear.overlay(alignment: captionAlignment(day)) { label }
                                }
                            }
                        }
                }
                .multilineTextAlignment(.center)
                .frame(minWidth: 0, maxWidth: .infinity)
            }
        }
        .padding(.leading, splitWeek && !stacksStripLabels ? nameColumn : 0)
        .accessibilityHidden(true)
    }

    private func captionAlignment(_ day: CalendarWeek.Day) -> Alignment {
        if day.key == snapshot.week.days.first?.key { return .leading }
        if day.key == snapshot.week.days.last?.key { return .trailing }
        return .center
    }

    @ViewBuilder private func stripRow(_ strip: HomeWeekStrip) -> some View {
        if stacksStripLabels {
            VStack(alignment: .leading, spacing: 2) {
                childLabel(strip)
                dates(strip)
            }
        } else {
            HStack(spacing: 0) {
                if splitWeek {
                    childLabel(strip)
                        .padding(.trailing, 5)
                        .frame(width: nameColumn, alignment: .leading)
                }
                dates(strip)
            }
        }
    }

    private func childLabel(_ strip: HomeWeekStrip) -> some View {
        Text(homeGivenNames(strip.children.map(\.firstName), locale: locale))
            .font(.system(size: (compact ? 12 : 13) * textScale, weight: .semibold))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityHidden(true)
    }

    private func dates(_ strip: HomeWeekStrip) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(snapshot.week.days.enumerated()), id: \.element.id) { index, day in
                let owner = strip.owners[index]
                let parent = snapshot.parents.first { $0.id == owner || $0.caregiverID == owner }
                // A Home week can start in the previous month. All earlier local days use Month's past appearance.
                let past = snapshot.day.calendar.compare(day.date, to: now, toGranularity: .day) == .orderedAscending
                let today = snapshot.day.calendar.isDate(day.date, inSameDayAs: now)
                CalendarDayCell(number: snapshot.day.calendar.component(.day, from: day.date),
                                font: .system(size: 15 * textScale), numberHeight: 27 * textScale,
                                topInset: 0, todaySize: 0, todayLabel: nil,
                                isPast: past, emphasized: today,
                                selection: today ? .band(leading: index == 0, trailing: index == 6) : .none)
                    .background {
                        if let parent {
                            CalendarMonthParent.calendarBandColor(scheme: scheme, contrast: contrast, sage: parent.isSage, past: past)
                                .overlay { if differentiate && parent.isSage { CalendarStripes() } }
                        } else {
                            Color(uiColor: .tertiarySystemFill)
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(cellLabel(day: day.date, strip: strip, owner: owner, today: today))
                    .accessibilityIdentifier("home-custody-date-" + (strip.children.first?.id ?? "") + "-" + day.key)
            }
        }
        .clipShape(.capsule)
    }

    private func cellLabel(day: Date, strip: HomeWeekStrip, owner: String?, today: Bool) -> String {
        let children = strip.children.map(\.firstName).formatted(.list(type: .and).locale(locale))
        let assignment = owner.map { String(localized: "\(children) with \(caregiverName($0))", locale: locale) }
            ?? String(localized: "\(children), unassigned night", locale: locale)
        return [snapshot.day.fullDate(day), today ? CalendarTodayMarker.label(in: locale) : nil, assignment]
            .compactMap { $0 }.joined(separator: ", ")
    }

    private var legend: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) { legendEntries }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 6) { legendEntries }
        }
        .font(.system(size: 12 * textScale))
        .foregroundStyle(.secondary)
    }

    @ViewBuilder private var legendEntries: some View {
        ForEach(snapshot.parents, id: \.caregiverID) { parent in
            HStack(spacing: 6) {
                CalendarWeekSwatch(parent: parent, size: 9)
                Text(parent.name)
                    .accessibilityIdentifier("home-custody-legend-" + parent.id)
            }
        }
    }

    private func pickupRow(_ pickup: HomeCustodyPickup, isPreview: Bool) -> some View {
        let parent = snapshot.parents.first { $0.id == pickup.recipientID || $0.caregiverID == pickup.recipientID }
        let recipient = String(localized: "To \(caregiverName(pickup.recipientID))", locale: locale)
        let children = String(localized: "For \(homeGivenNames(pickup.children.map(\.firstName), locale: locale))", locale: locale)
        let time = pickup.instant.map { snapshot.day.format($0, style: .dateTime.hour().minute().locale(locale)) }
        let fullDate = snapshot.day.format(pickup.date, style: .dateTime.weekday(.wide).month(.wide).day().year().locale(locale))
        let palette = FamilySetupPalette(scheme: scheme, contrast: contrast)
        let recipientColor = parent?.pickupRecipientColor(in: palette) ?? .primary
        let section = isPreview ? "today" : "later"
        let instantKey = pickup.instant.map { String($0.timeIntervalSinceReferenceDate) } ?? "untimed"
        let identifier = "home-pickup-\(section)-\(pickup.recipientID)-\(snapshot.day.key(pickup.date))-\(instantKey)"
        let needsFullTextWidth = (compact && typeSize >= .accessibility4) || typeSize == .accessibility5
        let layout = needsFullTextWidth ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                                        : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        return layout {
            PickupDateBadge(date: pickup.date, day: snapshot.day, parent: parent)
            VStack(alignment: .leading, spacing: 3) {
                let recipientLabel = Text(recipient)
                    .font(.system(size: 14 * textScale, weight: .semibold))
                    .foregroundStyle(recipientColor)
                    .brightness(scheme == .light && contrast == .standard ? -0.08 : 0)
                if let time {
                    let timeLabel = Text(time)
                        .font(.system(size: 20 * textScale, weight: .bold))
                        .monospacedDigit()
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: compact ? 6 : 9) {
                            timeLabel
                            recipientLabel
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading, spacing: 3) {
                            timeLabel
                            recipientLabel
                        }
                    }
                    .frame(minHeight: 23 * textScale)
                } else {
                    recipientLabel.frame(minHeight: 23 * textScale)
                }
                Text(children)
                    .font(.system(size: 15 * textScale))
                    .foregroundStyle(contrast == .increased ? palette.ink : palette.secondaryInk)
                    .frame(minHeight: 19 * textScale)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityRepresentation {
            Text(verbatim: [fullDate, time, recipient, children].compactMap { $0 }.joined(separator: ", "))
                .accessibilityIdentifier(identifier)
        }
    }

    private func caregiverName(_ id: String?) -> String {
        guard let id else { return String(localized: "Unassigned", locale: locale) }
        return snapshot.parents.first { $0.id == id || $0.caregiverID == id }?.name
            ?? CalendarMonthParent.name(for: id, in: snapshot.parents, agreement: nil, store: store)
    }

}
