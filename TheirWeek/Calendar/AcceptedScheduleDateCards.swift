import SwiftUI

struct AcceptedScheduleDateCards: View {
    let dates: AcceptedScheduleDates
    let day: FamilyDay
    let parents: [CalendarMonthParent]
    let childNames: [String: String]
    var listIdentifier: String = "accepted-swap-list"
    var showsMonthDisclosures = false

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale
    @ScaledMetric(relativeTo: .body) private var minimumColumnWidth: CGFloat = 44
    @State private var width: CGFloat = 0
    @State private var expandedMonths: Set<String>?

    var body: some View {
        Group {
            if dates.canUseStrips && !typeSize.isAccessibilitySize {
                // The strip layout reports its true ideal width, including the
                // caregiver labels. Never truncate a label across its columns.
                ViewThatFits(in: .horizontal) {
                    VStack(spacing: 14) {
                        ForEach(dates.months) { month in
                            stripCard(month)
                        }
                    }
                    listCard
                }
            } else {
                listCard
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private func stripCard(_ month: AcceptedScheduleDates.Month) -> some View {
        let columns = width > 0 ? max(2, min(7, Int(width / minimumColumnWidth))) : 7
        let rows = month.runs.flatMap { run in
            stride(from: 0, to: run.count, by: columns).map { offset in
                Array(run[offset..<min(offset + columns, run.count)])
            }
        }

        return VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                monthHeading(month)
                Spacer(minLength: 4)
                Text(month.nights.count == 1 ? "1 night" : "\(month.nights.count) nights")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            Divider().padding(.horizontal, 12)
            ForEach(rows, id: \.first?.id) { row in
                if row.first?.id != month.nights.first?.id { Divider() }
                dateStrip(row)
            }
        }
        .acceptedDateCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("accepted-swap-strip-" + month.id)
    }

    private func dateStrip(_ nights: [AcceptedScheduleDates.Night]) -> some View {
        let bands = ParentBand.group(nights)
        return VStack(spacing: 0) {
            ReceiptColumns(spans: nights.map { _ in 1 }) {
                ForEach(nights) { night in
                    VStack(spacing: 2) {
                        Text(formatted(night.date, .dateTime.weekday(.abbreviated)))
                            .font(.subheadline).foregroundStyle(.secondary)
                        Text(formatted(night.date, .dateTime.day()))
                            .font(.title2.weight(.semibold))
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .leading) {
                        if night.id != nights.first?.id {
                            Rectangle().fill(Color(uiColor: .separator)).frame(width: 0.5)
                                .accessibilityHidden(true)
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(accessibleNight(night))
                    .accessibilityIdentifier("accepted-night-" + night.id)
                }
            }
            ReceiptColumns(spans: bands.map(\.count)) {
                ForEach(bands) { band in
                    Text(withParent(band.parentID))
                        .font(.headline)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity)
                        .background(color(band.parentID, swatch: false))
                        .accessibilityHidden(true)
                }
            }
        }
    }

    private var listCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsMonthDisclosures {
                ScheduleMonthAccordion(months: dates.months, expandedMonths: $expandedMonths,
                                       identifier: "accepted-month-", title: { formatted($0.start, .dateTime.month(.wide).year()) },
                                       countLabel: { $0.nights.count == 1 ? Text("1 night") : Text("\($0.nights.count) nights") },
                                       rows: nightRows)
            } else {
                ForEach(dates.months) { month in
                    if month.id != dates.months.first?.id { Divider().padding(.horizontal, 14) }
                    monthHeading(month).padding(.horizontal, 14).padding(.vertical, 10)
                    nightRows(month)
                }
            }
        }
        .acceptedDateCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(listIdentifier)
    }

    private func nightRows(_ month: AcceptedScheduleDates.Month) -> some View {
        ForEach(month.nights) { night in
            Divider().padding(.horizontal, 14)
            listRow(night).padding(.horizontal, 14)
        }
    }

    private func monthHeading(_ month: AcceptedScheduleDates.Month) -> some View {
        Text(formatted(month.start, .dateTime.month(.wide).year()))
            .font(.headline).accessibilityAddTraits(.isHeader)
    }

    private func listRow(_ night: AcceptedScheduleDates.Night) -> some View {
        let date = Text(formatted(night.date, .dateTime.weekday(.abbreviated).month(.abbreviated).day()))
        return ViewThatFits(in: .horizontal) {
            ReceiptColumns(spans: [1, 1]) {
                date.fixedSize(horizontal: true, vertical: false)
                    .padding(.trailing, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                assignments(night).fixedSize(horizontal: true, vertical: false)
                    .padding(.leading, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 6) {
                date.fontWeight(.semibold)
                assignments(night)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibleNight(night))
        .accessibilityIdentifier("accepted-night-" + night.id)
    }

    private func assignments(_ night: AcceptedScheduleDates.Night) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if night.assignments.isEmpty { Text("Assignment unavailable").foregroundStyle(.secondary) }
            ForEach(night.assignments) { assignment in
                let name = parents.first(where: { $0.id == assignment.parentID })?.name ?? "Parent"
                CaregiverAvatarRow(personID: assignment.parentID, name: name) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(withParent(assignment.parentID))
                        if night.assignments.count > 1 || assignment.childIDs != dates.childIDs {
                            Text(names(assignment.childIDs)).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func accessibleNight(_ night: AcceptedScheduleDates.Night) -> String {
        let date = formatted(night.date, .dateTime.weekday(.wide).month(.wide).day().year())
        let caregivers = night.assignments.map { withParent($0.parentID) + ", " + names($0.childIDs) }
        return ([date] + (caregivers.isEmpty ? ["Assignment unavailable"] : caregivers)).joined(separator: ". ")
    }

    private func names(_ ids: [String]) -> String {
        ids.map { childNames[$0] ?? "Child" }.formatted(.list(type: .and).locale(locale))
    }

    private func withParent(_ id: String) -> String {
        parents.first(where: { $0.id == id }).map { "With " + $0.name } ?? "Caregiver unavailable"
    }

    private func color(_ id: String, swatch: Bool) -> Color {
        guard let parent = parents.first(where: { $0.id == id }) else { return Color(uiColor: .systemGray3) }
        return CalendarMonthParent.color(scheme: scheme, sage: parent.isSage, swatch: swatch)
    }

    private func formatted(_ date: Date, _ style: Date.FormatStyle) -> String {
        day.format(date, style: style.locale(locale))
    }
}

/// The recurring-cycle receipt and request history share this month disclosure and reading order.
struct ScheduleMonthAccordion<Month: Identifiable, Rows: View>: View where Month.ID == String {
    let months: [Month]
    @Binding var expandedMonths: Set<String>?
    let identifier: String
    var minimumHeaderHeight: CGFloat = 44
    let title: (Month) -> String
    let countLabel: (Month) -> Text
    @ViewBuilder let rows: (Month) -> Rows

    var body: some View {
        let expanded = expandedMonths ?? Set(months.prefix(1).map(\.id))
        ForEach(months) { month in
            let isOpen = expanded.contains(month.id)
            header(month, isOpen: isOpen) {
                expandedMonths = expanded.symmetricDifference([month.id])
            }
            .overlay(alignment: .top) {
                if month.id != months.first?.id {
                    VStack(spacing: 0) { Divider() }.padding(.horizontal, 14)
                }
            }
            if isOpen { rows(month) }
        }
    }

    private func header(_ month: Month, isOpen: Bool, toggle: @escaping () -> Void) -> some View {
        let name = title(month)
        let heading = Text(name).font(.headline)
        let count = countLabel(month)
        let caption = count.font(.subheadline).foregroundStyle(.secondary)
        return Button(action: toggle) {
            HStack(spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        heading.fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 0)
                        caption.fixedSize(horizontal: true, vertical: false)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        heading
                        caption
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: isOpen ? "chevron.down" : "chevron.forward")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .frame(minHeight: minimumHeaderHeight)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityValue(Text("\(count), \(isOpen ? Text("Expanded") : Text("Collapsed"))"))
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier(identifier + month.id)
    }
}

private struct ParentBand: Identifiable {
    let id: String
    let parentID: String
    var count: Int

    static func group(_ nights: [AcceptedScheduleDates.Night]) -> [Self] {
        var bands: [Self] = []
        for night in nights {
            guard let parent = night.assignments.first else { continue }
            if bands.last?.parentID == parent.parentID {
                bands[bands.count - 1].count += 1
            } else {
                bands.append(Self(id: night.id, parentID: parent.parentID, count: 1))
            }
        }
        return bands
    }
}

/// Dates and bands share these boundaries. The minimum width is the widest
/// natural label divided by its span, multiplied by the number of columns.
struct ReceiptColumns: Layout {
    let spans: [Int]

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let columns = CGFloat(spans.reduce(0, +))
        guard columns > 0 else { return .zero }
        let width: CGFloat
        if let proposed = proposal.width {
            width = proposed
        } else {
            let minimumColumn = zip(subviews, spans).map { view, span in
                view.sizeThatFits(.unspecified).width / CGFloat(span)
            }.max() ?? 0
            width = columns * minimumColumn
        }
        let height = zip(subviews, spans).map { view, span in
            view.sizeThatFits(.init(width: width * CGFloat(span) / columns, height: nil)).height
        }.max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let columns = CGFloat(spans.reduce(0, +))
        guard columns > 0 else { return }
        var column = 0
        for (view, span) in zip(subviews, spans) {
            let position = CGPoint(x: bounds.minX + bounds.width * CGFloat(column) / columns, y: bounds.minY)
            view.place(at: position, anchor: .topLeading,
                       proposal: .init(width: bounds.width * CGFloat(span) / columns, height: bounds.height))
            column += span
        }
    }
}

private extension View {
    func acceptedDateCard() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .background(ModalSheetColors.card)
            .clipShape(.rect(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(Color(uiColor: .separator), lineWidth: 0.5) }
    }
}
