import SwiftUI

/// Pending details, private edits and edit review use the same requester-first comparison.
struct PendingSwapCalendarCard: View {
    struct Receipt {
        let reviewing: Bool
        let children: String
        let sentDate: String?
    }

    let record: FamilyRecord
    let plan: SwapReviewPlan
    let requester: CalendarMonthParent
    let reviewer: CalendarMonthParent
    let day: FamilyDay
    @Binding var expanded: Bool
    var editNights: ((String) -> Void)? = nil
    var receipt: Receipt?

    @Environment(AppStore.self) private var store
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var scale = 1.0

    private var showsMonths: Bool {
        guard let first = plan.nights.first?.date, let last = plan.nights.last?.date else { return false }
        return !day.calendar.isDate(first, equalTo: last, toGranularity: .month)
    }
    private var showsYears: Bool {
        guard let first = plan.nights.first?.date, let last = plan.nights.last?.date else { return false }
        return !day.calendar.isDate(first, equalTo: last, toGranularity: .year)
    }

    private func formatted(_ date: Date, _ style: Date.FormatStyle) -> String {
        day.format(date, style: style.locale(locale))
    }

    private var period: String? {
        guard let first = plan.nights.first?.date, let last = plan.nights.last?.date else { return nil }
        if !showsMonths { return formatted(first, .dateTime.month(.wide).year()) }
        var style = Date.IntervalFormatStyle().month(.abbreviated).year().locale(locale)
        style.timeZone = day.calendar.timeZone
        style.calendar = day.calendar
        return style.format(first..<last).components(separatedBy: "–")
            .map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "–")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let receipt {
                VStack(alignment: .leading, spacing: 4) {
                    let status = receipt.reviewing
                        ? Text("\(requester.name) requested a swap")
                        : Text("Waiting for \(reviewer.name)")
                    status.font(.title3.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("schedule-request-status")
                        .accessibilitySortPriority(7)
                    Text("For \(receipt.children)")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .accessibilityIdentifier("schedule-request-children")
                        .accessibilitySortPriority(6)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 14)
                Divider()
            }

            conditionHeading
                .accessibilityIdentifier("swap-review-condition")
                .accessibilitySortPriority(5)
                .padding(.top, 12)
                .padding(.bottom, 8)

            parentRows

            Divider().padding(.top, editNights == nil ? 4 : 9)
            if let editNights {
                editRow(for: requester, requesterSide: true, action: editNights)
                Divider()
                editRow(for: reviewer, requesterSide: false, action: editNights)
            } else {
                Button { expanded.toggle() } label: {
                    HStack(spacing: 8) {
                        Text("Night-by-night changes")
                        Spacer(minLength: 0)
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.semibold))
                            .accessibilityHidden(true)
                    }
                    .font(.system(size: 15 * scale))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
                .accessibilityValue(expanded ? Text("Expanded") : Text("Collapsed"))
                .accessibilityIdentifier("swap-review-details")
                .accessibilitySortPriority(0.5)
                if expanded { nightChanges.padding(.bottom, 9) }
            }

            if let receipt {
                Divider()
                let byline = receipt.sentDate.map { Text("Sent by \(requester.name) · \($0)") }
                    ?? Text("Sent by \(requester.name)")
                byline.font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
                    .padding(.bottom, 10)
                    .accessibilityIdentifier("schedule-request-sender")
                    .accessibilitySortPriority(-1)
            }
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ModalSheetColors.card, in: RoundedRectangle(cornerRadius: 15))
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var conditionHeading: some View {
        let context = period
        let spoken = context.map { Text("If accepted · \($0)") } ?? Text("If accepted")
        if receipt != nil {
            let condition = Text("If accepted").font(.subheadline.weight(.semibold))
            let date = context.map { Text($0).font(.subheadline).foregroundStyle(.secondary) }
            SwapColumnHeading(scale: scale) {
                condition
                date
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityRepresentation { spoken.accessibilityAddTraits(.isHeader) }
        } else {
            spoken.font(.system(size: 13 * scale)).foregroundStyle(.secondary)
        }
    }

    private func editRow(for parent: CalendarMonthParent, requesterSide: Bool, action: @escaping (String) -> Void) -> some View {
        Button { action(parent.id) } label: {
            HStack(spacing: 8) {
                Text("Edit nights \(parent.name) gets").fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .font(.subheadline)
        .foregroundStyle(.tint)
        .buttonStyle(.plain)
        .accessibilityIdentifier(requesterSide ? "swap-edit-nights-return" : "swap-edit-nights-cover")
    }

    private struct BandDate: Identifiable {
        let date: Date
        let startsRun: Bool
        let endsRun: Bool
        let startsMonth: Bool
        var id: Date { date }
    }

    private func bandDates(for parent: CalendarMonthParent) -> [BandDate] {
        let dates = plan.nights.filter { $0.proposed?.id == parent.id }.map(\.date)
        let runs = SwapReviewDateLayout.runs(from: dates, day: day)
        var previous: Date?
        return runs.flatMap { run in
            run.dates.map { date in
                let beginsMonth = previous.map { !day.calendar.isDate($0, equalTo: date, toGranularity: .month) } ?? true
                previous = date
                return BandDate(date: date, startsRun: date == run.id, endsRun: date == run.end, startsMonth: beginsMonth)
            }
        }
    }

    private var parentRows: some View {
        let firstDates = bandDates(for: requester)
        let secondDates = bandDates(for: reviewer)
        return ParentBandRows(firstStarts: firstDates.map(\.startsRun), secondStarts: secondDates.map(\.startsRun),
                              showsMonths: showsMonths, scale: scale, stacked: typeSize.isAccessibilitySize,
                              alignWithPeriod: receipt != nil) {
            caregiverHeading(requester, count: firstDates.count, requesterSide: true)
            ForEach(firstDates) { bandCell($0, parent: requester, requesterSide: true) }
            Divider().accessibilityHidden(true)
            caregiverHeading(reviewer, count: secondDates.count, requesterSide: false)
            ForEach(secondDates) { bandCell($0, parent: reviewer, requesterSide: false) }
        }
    }

    private func caregiverHeading(_ parent: CalendarMonthParent, count: Int, requesterSide: Bool) -> some View {
        HStack(spacing: 8) {
            ParentAvatar(name: parent.name, color: CalendarMonthParent.color(scheme: scheme, sage: parent.isSage, swatch: true),
                         photo: store.parentPhoto(for: parent.id), size: .small)
                .scaleEffect(21.0 / 19)
                .frame(width: 21, height: 21)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(parent.name) gets")
                    .font(.system(size: 15 * scale, weight: .medium))
                    .accessibilityIdentifier(requesterSide ? "swap-review-transfer-return" : "swap-review-transfer-cover")
                Group {
                    if count == 1 { Text("1 night") } else { Text("\(count) nights") }
                }
                .font(.system(size: 13 * scale))
                .foregroundStyle(.secondary)
                .accessibilityIdentifier(requesterSide ? "swap-review-count-return" : "swap-review-count-cover")
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilitySortPriority(requesterSide ? 4 : 2)
    }

    private func bandCell(_ entry: BandDate, parent: CalendarMonthParent, requesterSide: Bool) -> some View {
        let fill = CalendarMonthParent.calendarBandColor(scheme: scheme, contrast: contrast, sage: parent.isSage)
        let radius: CGFloat = 12.5 * scale
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: entry.startsRun ? radius : 0, bottomLeadingRadius: entry.startsRun ? radius : 0,
            bottomTrailingRadius: entry.endsRun ? radius : 0, topTrailingRadius: entry.endsRun ? radius : 0)
        let spokenDate = formatted(entry.date, .dateTime.weekday(.wide).month(.wide).day().year())
        return VStack(spacing: 0) {
            if showsMonths {
                Text(entry.startsMonth ? formatted(entry.date, .dateTime.month(.abbreviated)) : "")
                    .font(.system(size: 10.5 * scale, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(height: 13 * scale)
            }
            Text(formatted(entry.date, .dateTime.weekday(.abbreviated)))
                .font(.system(size: 12 * scale))
                .foregroundStyle(.secondary)
                .frame(height: 17 * scale)
            Text(formatted(entry.date, .dateTime.day()))
                .font(.system(size: 16.5 * scale, weight: .semibold))
                .frame(maxWidth: .infinity)
                .frame(height: 25 * scale)
                .background(fill, in: shape)
        }
        .accessibilityElement(children: .ignore)
        .accessibilitySortPriority(requesterSide ? 3 : 1)
        .accessibilityLabel(Text("\(spokenDate), \(parent.name) gets this night"))
        .accessibilityIdentifier("swap-review-date-" + (requesterSide ? "return-" : "cover-") + day.key(entry.date))
    }

    private func nightText(_ date: Date, full: Bool = false) -> String {
        if full { return formatted(date, .dateTime.weekday(.wide).month(.wide).day().year()) }
        let style = Date.FormatStyle.dateTime.weekday(.abbreviated).month(.abbreviated).day()
        return formatted(date, showsYears ? style.year() : style)
    }

    private var nightChanges: some View {
        let rows = plan.nightChanges(for: record, roster: store.children.map(CustodySetupChild.init),
                                    timeline: CustodyTimeline(records: store.records, zone: day.calendar.timeZone),
                                    parents: [requester, reviewer])
        return VStack(alignment: .leading, spacing: 0) {
            if rows.isEmpty {
                Text("No overnight assignments would change.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(rows) { night in
                if night.id != rows.first?.id { Divider().accessibilityHidden(true) }
                VStack(alignment: .leading, spacing: 6) {
                    let hasMultipleTransfers = night.transitions.count > 1
                    if hasMultipleTransfers {
                        Text(nightText(night.date)).font(.subheadline.weight(.semibold))
                    }
                    ForEach(night.transitions) { transition in
                        changeRow(date: hasMultipleTransfers ? nil : nightText(night.date), transition: transition)
                    }
                }
                .padding(.vertical, 5)
                .accessibilityRepresentation {
                    Text(verbatim: announcement(for: night))
                        .accessibilityIdentifier("swap-review-night-" + night.id)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilitySortPriority(-0.5)
    }

    private func children(in transition: SwapReviewPlan.Transition, spoken: Bool = false) -> String {
        let names = spoken ? transition.childNames.formatted(.list(type: .and).locale(locale))
                           : homeGivenNames(transition.childNames, locale: locale)
        return transition.isSingleChildSubset ? String(localized: "\(names) only") : names
    }

    private func scheduledLabel(for transition: SwapReviewPlan.Transition) -> String {
        guard let id = transition.currentID else { return String(localized: "No overnight assigned") }
        let name = CalendarMonthParent.name(for: id, in: [requester, reviewer], agreement: record, store: store)
        return String(localized: "Scheduled with \(name)")
    }

    private func announcement(for night: SwapReviewPlan.ChangedNight) -> String {
        let transfers = night.transitions.map { transition in
            let proposal = String(localized: "\(transition.proposed.name) if accepted")
            return "\(children(in: transition, spoken: true)). \(proposal). \(scheduledLabel(for: transition))."
        }
        return "\(nightText(night.date, full: true)), " + transfers.joined(separator: " ")
    }

    private func changeRow(date: String?, transition: SwapReviewPlan.Transition) -> some View {
        let subject = VStack(alignment: .leading, spacing: 2) {
            if let date { Text(date).font(.subheadline.weight(.semibold)) }
            Text(children(in: transition)).font(.footnote).foregroundStyle(.secondary)
        }
        let palette = FamilySetupPalette(scheme: scheme, contrast: contrast)
        let caregiver = Text(transition.proposed.name)
            .fontWeight(.semibold).foregroundStyle(transition.proposed.pickupRecipientColor(in: palette))
        func assignments(alignment: HorizontalAlignment) -> some View {
            VStack(alignment: alignment, spacing: 2) {
                Text("\(caregiver) if accepted").font(.subheadline)
                Text(scheduledLabel(for: transition)).font(.footnote)
            }
            .foregroundStyle(.secondary)
        }
        return ViewThatFits(in: .horizontal) {
            if !typeSize.isAccessibilitySize {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    subject.fixedSize()
                    Spacer(minLength: 10)
                    assignments(alignment: .trailing).fixedSize()
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                subject
                assignments(alignment: .leading)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The date context and the two caregiver bands share the same column boundary.
private func swapDateColumnStart(width: CGFloat, scale: CGFloat) -> CGFloat {
    min(125 * scale, width * 0.43)
}

private struct SwapColumnHeading: Layout {
    let scale: CGFloat

    private func columnProposals(width: CGFloat) -> [ProposedViewSize] {
        let start = swapDateColumnStart(width: width, scale: scale)
        return [.init(width: max(0, start - 8), height: nil), .init(width: width - start, height: nil)]
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 338 * scale
        let height = zip(subviews, columnProposals(width: width)).map { $0.sizeThatFits($1).height }.max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let columns = columnProposals(width: bounds.width)
        for (index, view) in subviews.enumerated() {
            let x = index == 0 ? 0 : swapDateColumnStart(width: bounds.width, scale: scale)
            view.place(at: CGPoint(x: bounds.minX + x, y: bounds.minY), anchor: .topLeading, proposal: columns[index])
        }
    }
}

/// Measure both strips together so a short leg always uses the same day width as the longer leg.
private struct ParentBandRows: Layout {
    let firstStarts: [Bool]
    let secondStarts: [Bool]
    let showsMonths: Bool
    let scale: CGFloat
    let stacked: Bool
    let alignWithPeriod: Bool

    private func geometry(width: CGFloat, subviews: Subviews) -> (frames: [CGRect], height: CGFloat) {
        let firstHeading = 0
        let separator = 1 + firstStarts.count
        let secondHeading = separator + 1
        let rows = [(firstHeading, firstStarts), (secondHeading, secondStarts)]
        let stripX = stacked && !alignWithPeriod ? 0 : swapDateColumnStart(width: width, scale: scale)
        let available = max(0, width - stripX)
        let headingWidth = stacked ? width : max(0, stripX - 8)
        let runGap: CGFloat = 7
        let cellHeight = (showsMonths ? 55.0 : 42.0) * scale
        let naturalWidth = rows.flatMap { heading, starts in
            starts.indices.map { subviews[heading + 1 + $0].sizeThatFits(.unspecified).width }
        }.max() ?? 0
        let minimum = max(25 * scale, ceil(naturalWidth) + 2)
        let fitting = rows.compactMap { _, starts -> CGFloat? in
            guard !starts.isEmpty else { return nil }
            let gaps = starts.dropFirst().filter { $0 }.count
            return (available - CGFloat(gaps) * runGap) / CGFloat(starts.count)
        }.min() ?? available
        let cellWidth = min(available, max(minimum, min(44 * scale, fitting)))

        var frames = Array(repeating: CGRect.zero, count: subviews.count)
        var rowTop: CGFloat = 0
        for (heading, starts) in rows {
            let labelHeight = subviews[heading].sizeThatFits(.init(width: headingWidth, height: nil)).height
            var x: CGFloat = 0, y: CGFloat = 0
            for (offset, beginsRun) in starts.enumerated() {
                if x > 0 && beginsRun { x += runGap }
                if x > 0 && x + cellWidth > available + 0.01 {
                    x = 0
                    y += cellHeight + 6
                }
                frames[heading + 1 + offset] = CGRect(x: stripX + x, y: y, width: cellWidth, height: cellHeight)
                x += cellWidth
            }
            let bandHeight = starts.isEmpty ? 0 : y + cellHeight
            let minimumHeight = (showsMonths ? 71.0 : 59.0) * scale
            let contentHeight = stacked ? labelHeight + 6 + bandHeight : max(labelHeight, bandHeight)
            let rowHeight = max(minimumHeight, contentHeight + 12)
            let headerY = rowTop + (stacked ? 6 : (rowHeight - labelHeight) / 2)
            let stripY = stacked ? headerY + labelHeight + 6 : rowTop + (rowHeight - bandHeight) / 2
            frames[heading] = CGRect(x: 0, y: headerY, width: headingWidth, height: labelHeight)
            for offset in starts.indices { frames[heading + 1 + offset].origin.y += stripY }
            rowTop += rowHeight
            if heading == firstHeading {
                let hairline = subviews[separator].sizeThatFits(.init(width: width, height: nil)).height
                frames[separator] = CGRect(x: 0, y: rowTop, width: width, height: hairline)
                rowTop += hairline
            }
        }
        return (frames, rowTop)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 338 * scale
        return CGSize(width: width, height: geometry(width: width, subviews: subviews).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, geometry(width: bounds.width, subviews: subviews).frames) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }
}
