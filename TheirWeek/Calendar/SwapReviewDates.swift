import SwiftUI

/// Builds one caregiver's part of the exchange using civil dates in the family's calendar.
struct SwapReviewDateLayout {
    struct Run: Identifiable {
        var dates: [Date]
        var id: Date { dates[0] }
        var end: Date { dates[dates.count - 1] }
    }

    struct Month: Identifiable {
        let id: Date
        let title: String
        let titleWidth: CGFloat
        var runs: [Run]
        var count: Int { runs.reduce(0) { $0 + $1.dates.count } }

        func width(column: CGFloat, gap: CGFloat) -> CGFloat {
            max(titleWidth, CGFloat(count) * column + CGFloat(runs.count - 1) * gap)
        }
    }

    let day: FamilyDay
    let locale: Locale
    let includesYears: Bool
    let scale: CGFloat
    let runs: [Run]
    private(set) var bandRows: [[Month]]

    var runGap: CGFloat { 7 * scale }
    var monthGap: CGFloat { 18 * scale }
    var hiddenNightCount: Int {
        guard bandRows.isEmpty else { return 0 }
        return runs.dropFirst(2).reduce(0) { $0 + $1.dates.count }
    }

    /// Fit both calendars into the caregiver name column using the same width for each day.
    static func exchange(offered: [Date], requested: [Date], day: FamilyDay, locale: Locale,
                         includesYears: Bool, availableWidth: CGFloat, scale: CGFloat)
        -> (offered: Self, requested: Self, columnWidth: CGFloat) {
        let width = max(0, availableWidth)
        let bandDates = [offered, requested].filter { $0.count <= 7 }.flatMap { $0 }
        let weekdayFont = UIFont.systemFont(ofSize: 14 * scale)
        let numeralFont = UIFont.systemFont(ofSize: 24 * scale, weight: .bold)
        let widestLabel = bandDates.map { date in
            let weekday = day.format(date, style: .dateTime.weekday(.abbreviated).locale(locale))
            let numeral = day.format(date, style: .dateTime.day().locale(locale))
            return max(textWidth(weekday, font: weekdayFont), textWidth(numeral, font: numeralFont))
        }.max() ?? 0
        let minimumColumn = max(43 * scale, widestLabel + 10 * scale)
        func layout(_ dates: [Date]) -> Self {
            Self(dates: dates, day: day, locale: locale, includesYears: includesYears, scale: scale,
                 availableWidth: width, column: minimumColumn)
        }
        var offer = layout(offered)
        var request = layout(requested)
        // Use one presentation for the exchange even when only one side fits the grid.
        if offer.bandRows.isEmpty || request.bandRows.isEmpty {
            offer.bandRows = []
            request.bandRows = []
            return (offer, request, min(width, minimumColumn))
        }
        let rows = offer.bandRows + request.bandRows
        let extra = rows.reduce(20 * scale) { limit, row in
            let freeWidth = width - rowWidth(row, column: minimumColumn, scale: scale)
            let count = row.reduce(0) { $0 + $1.count }
            return min(limit, max(0, freeWidth) / CGFloat(count))
        }
        let column = min(width, minimumColumn + extra)
        return (offer, request, column)
    }

    private init(dates: [Date], day: FamilyDay, locale: Locale, includesYears: Bool, scale: CGFloat,
                 availableWidth: CGFloat, column: CGFloat) {
        self.day = day
        self.locale = locale
        self.includesYears = includesYears
        self.scale = scale
        let dates = dates.sorted()
        runs = Self.runs(from: dates, day: day)
        // A full week or a long set is easier to scan as inclusive ranges.
        bandRows = dates.count <= 7 && runs.allSatisfy { $0.dates.count < 7 }
            ? Self.fittingRows(dates: dates, day: day, locale: locale, includesYears: includesYears,
                               width: availableWidth, column: column, scale: scale)
            : []
    }

    func shortDate(_ date: Date) -> String {
        let style = Date.FormatStyle.dateTime.weekday(.abbreviated).month(.abbreviated).day().locale(locale)
        return day.format(date, style: includesYears ? style.year() : style)
    }

    func rangeLabel(_ run: Run) -> String {
        day.swapDateRange(from: run.id, through: run.end, includingYear: includesYears, locale: locale)
    }

    static func runs(from dates: [Date], day: FamilyDay) -> [Run] {
        var result: [Run] = []
        for date in dates {
            if let previous = result.last, day.calendar.isDate(day.adding(1, to: previous.end), inSameDayAs: date) {
                result[result.count - 1].dates.append(date)
            } else {
                result.append(Run(dates: [date]))
            }
        }
        return result
    }

    private static func textWidth(_ text: String, font: UIFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    private static func rowWidth(_ row: [Month], column: CGFloat, scale: CGFloat) -> CGFloat {
        row.reduce(CGFloat.zero) { $0 + $1.width(column: column, gap: 7 * scale) }
            + CGFloat(row.count - 1) * 18 * scale
    }

    /// Keep a run whole. A gap or month boundary can start a new row.
    private static func fittingRows(dates: [Date], day: FamilyDay, locale: Locale, includesYears: Bool,
                                    width: CGFloat, column: CGFloat, scale: CGFloat) -> [[Month]] {
        var rows: [[Month]] = []
        var row: [Month] = []
        let monthDates = Dictionary(grouping: dates) { String(day.key($0).prefix(7)) }
        for key in monthDates.keys.sorted() {
            guard let dates = monthDates[key], let first = dates.first else { continue }
            let monthStyle = Date.FormatStyle.dateTime.month(.wide).locale(locale)
            let title = day.format(first, style: includesYears ? monthStyle.year() : monthStyle)
            let titleWidth = min(width, textWidth(title, font: .systemFont(ofSize: 16 * scale, weight: .bold)))
            for run in runs(from: dates, day: day) {
                let month = Month(id: first, title: title, titleWidth: titleWidth, runs: [run])
                var next = row
                if next.last?.id == first { next[next.count - 1].runs.append(run) }
                else { next.append(month) }
                if rowWidth(next, column: column, scale: scale) <= width { row = next }
                else {
                    guard rows.isEmpty, !row.isEmpty, month.width(column: column, gap: 7 * scale) <= width else { return [] }
                    rows.append(row)
                    row = [month]
                }
            }
        }
        if !row.isEmpty { rows.append(row) }
        return rows
    }
}

struct SwapReviewDates: View {
    let layout: SwapReviewDateLayout
    let columnWidth: CGFloat
    let owner: CalendarMonthParent
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if !layout.bandRows.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(layout.bandRows, id: \.first?.runs.first?.id) { row in
                    bandRow(row)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(layout.runs.prefix(2)) { run in
                    rangeRow(run)
                }
            }
        }
    }

    private func bandRow(_ row: [SwapReviewDateLayout.Month]) -> some View {
        HStack(alignment: .top, spacing: layout.monthGap) {
            ForEach(row) { month in
                VStack(alignment: .leading, spacing: 5) {
                    Text(month.title)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(alignment: .bottom, spacing: layout.runGap) {
                        ForEach(month.runs) { run in
                            dateBand(run, column: columnWidth)
                        }
                    }
                }
                .frame(width: month.width(column: columnWidth, gap: layout.runGap), alignment: .leading)
            }
        }
    }

    private func dateBand(_ run: SwapReviewDateLayout.Run, column: CGFloat) -> some View {
        let fill = CalendarMonthParent.calendarBandColor(scheme: scheme, contrast: contrast, sage: owner.isSage)
        return VStack(spacing: 3) {
            HStack(spacing: 0) {
                ForEach(run.dates, id: \.self) { date in
                    Text(layout.day.format(date, style: .dateTime.weekday(.abbreviated).locale(layout.locale)))
                        .font(.system(size: 14 * layout.scale)).frame(width: column)
                }
            }
            HStack(spacing: 0) {
                ForEach(run.dates, id: \.self) { date in
                    Text(layout.day.format(date, style: .dateTime.day().locale(layout.locale)))
                        .font(.system(size: 24 * layout.scale, weight: .bold))
                        .frame(width: column)
                        .frame(minHeight: 34 * layout.scale)
                }
            }
            .background(fill, in: Capsule())
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(run.dates.map(layout.shortDate).formatted(.list(type: .and).locale(layout.locale)))
        .accessibilityIdentifier(rangeIdentifier(run))
    }

    private func rangeRow(_ run: SwapReviewDateLayout.Run) -> some View {
        let dates = Text(layout.rangeLabel(run)).font(.title2.bold())
        let count = run.dates.count == 1 ? Text("1 night") : Text("\(run.dates.count) nights")
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                dates.fixedSize()
                Spacer(minLength: 0)
                count.foregroundStyle(.secondary).fixedSize()
            }
            VStack(alignment: .leading, spacing: 3) {
                dates
                count.foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(rangeIdentifier(run))
    }

    private func rangeIdentifier(_ run: SwapReviewDateLayout.Run) -> String {
        "swap-review-range-" + layout.day.key(run.id)
    }
}
