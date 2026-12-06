import SwiftUI

private let swapRequestContentInset: CGFloat = 20

struct SwapReview: View {
    let schedule: SwapSchedule
    let nights: SwapNights
    let issue: String?
    let error: String?
    let sending: Bool
    let sendTitle: String
    let backTitle: LocalizedStringKey
    let send: () -> Void
    let close: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale

    var body: some View {
        let plan = SwapReviewPlan(schedule: schedule, nights: nights)
        let ids = schedule.children.map(\.id)
        let names = ids.compactMap { schedule.childNames[$0] }.formatted(.list(type: .and).locale(locale))
        VStack(spacing: 0) {
            SwapExchangeContent(plan: plan, day: schedule.day, childIDs: ids, childNames: schedule.childNames, presentation: .draft) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(plan.exchangeSummary)
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("swap-review-headline")
                    Text("For \(names)")
                        .font(.body).foregroundStyle(.secondary)
                        .accessibilityIdentifier("swap-review-children")
                }
            } below: {
                if typeSize.isAccessibilitySize { condition }
            }
            SwapRequestFooter(surface: .clear) {
                if !typeSize.isAccessibilitySize { condition }
            } action: {
                Button(error == nil ? sendTitle : "Retry sending request", action: send)
                    .buttonStyle(PrimaryAction())
                    .disabled(sending || issue != nil)
                    .accessibilityIdentifier("swap-review-send")
            }
        }
        .disabled(sending)
        .swapNavigation(title: "Review swap", backTitle: backTitle, sending: sending, close: close)
    }

    @ViewBuilder private var condition: some View {
        if let feedback = error ?? issue {
            Text(feedback)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("swap-validation")
        } else {
            Text("The schedule changes when \(schedule.otherName) accepts.")
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("swap-review-acceptance")
        }
    }

}

struct SwapRequestFooter<Message: View, Action: View>: View {
    var surface = ModalSheetColors.surface
    var messageSpacing: CGFloat = 18
    var verticalInsets = EdgeInsets(top: 12, leading: 0, bottom: 8, trailing: 0)
    @ViewBuilder let message: () -> Message
    @ViewBuilder let action: () -> Action

    var body: some View {
        VStack(spacing: messageSpacing) {
            message()
            action()
        }
        .padding(.horizontal, swapRequestContentInset)
        .padding(verticalInsets)
        .background(surface)
        .confirmationActionBar()
    }
}

private func nightCount(_ count: Int) -> String {
    count == 1 ? String(localized: "1 night") : String(localized: "\(count) nights")
}

extension SwapReviewPlan {
    var exchangeSummary: String {
        String(localized: "\(nightCount(count(for: .cover))) for \(nightCount(count(for: .returnNights)))")
    }
}

struct SwapExchangeContent<Header: View, Below: View>: View {
    enum Presentation: Equatable {
        case draft, recorded(historical: Bool)

        var usesPreview: Bool {
            switch self {
            case .draft: true
            case .recorded: false
            }
        }
    }

    let plan: SwapReviewPlan
    let day: FamilyDay
    let childIDs: [String]
    let childNames: [String: String]
    let presentation: Presentation
    var headerMargins: (top: CGFloat, bottom: CGFloat) = (16, 16)
    @ViewBuilder let header: () -> Header
    @ViewBuilder let below: () -> Below

    @State private var showsDetails = false
    @AccessibilityFocusState(for: .voiceOver) private var disclosureFocused: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale
    @ScaledMetric(relativeTo: .body) private var dateScale: CGFloat = 1
    private let reviewAvatarSize = ParentAvatar.Size.primary

    private enum Anchor { case summary, details }

    private var historical: Bool { presentation == .recorded(historical: true) }
    private var beforeHeading: String { historical ? String(localized: "At the time") : String(localized: "Now") }
    private var tableBeforeHeading: String { historical ? beforeHeading : String(localized: "Current plan") }
    private var missingAssignment: String { historical ? String(localized: "Not recorded") : String(localized: "Unscheduled") }
    private var afterHeading: String {
        historical || presentation.usesPreview ? String(localized: "Proposed") : String(localized: "If accepted")
    }

    var body: some View {
        let includesYears = plan.nights.first?.id.prefix(4) != plan.nights.last?.id.prefix(4)
        let usesPreview = presentation.usesPreview
        let outerInset: CGFloat = usesPreview ? 12 : 20
        let cardInset: CGFloat = 16
        let sectionSpacing: CGFloat = usesPreview ? 6 : 16
        let insets: (header: CGFloat, disclosure: CGFloat) = switch presentation {
        case .draft: (6, 4)
        case .recorded: (0, 0)
        }
        GeometryReader { viewport in
            let nameColumnWidth = viewport.size.width - 2 * (outerInset + cardInset)
                - reviewAvatarSize.diameter - reviewAvatarSize.gap
            let sides = usesPreview ? exchangeSides(width: nameColumnWidth, includesYears: includesYears) : []
            let hasHiddenDates = sides.contains { $0.receivingParent != nil && $0.dates.hiddenNightCount > 0 }
            ScrollViewReader { scroller in
                ScrollView {
                    VStack(alignment: .leading, spacing: sectionSpacing) {
                        header()
                            .padding(.horizontal, insets.header)
                            .padding(.bottom, presentation == .draft ? 14 : headerMargins.bottom - sectionSpacing)
                            .id(Anchor.summary)

                        if usesPreview {
                            VStack(alignment: .leading, spacing: 16) {
                                Text("If accepted")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .accessibilityIdentifier("swap-review-condition")
                                ForEach(sides, id: \.side) { side in
                                    if side.side != sides.first?.side { exchangeDivider }
                                    exchangeSide(side, includesYears: includesYears) {
                                        if showsDetails {
                                            scrollToNightDetails(scroller)
                                        } else {
                                            showsDetails = true
                                        }
                                    }
                                }
                            }
                            .reviewCard(horizontalInset: cardInset, verticalInset: 16)
                        } else {
                            transferCard(.cover, plan: plan, includesYears: includesYears)
                            Text("In exchange").font(.subheadline).padding(.leading, 4)
                            transferCard(.returnNights, plan: plan, includesYears: includesYears)
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            disclosureButton(disclosureTitle(hasHiddenDates: hasHiddenDates),
                                             chevron: showsDetails ? "chevron.up" : "chevron.down") {
                                showsDetails.toggle()
                            }
                            .padding(.horizontal, insets.disclosure)
                            .accessibilityValue(showsDetails ? "Expanded" : "Collapsed")
                            .accessibilityIdentifier("swap-review-disclosure")
                            .accessibilityFocused($disclosureFocused)
                            if showsDetails {
                                nightTable(plan.nights, includesYears: includesYears,
                                           cardWidth: viewport.size.width - 2 * outerInset)
                            }
                        }
                        .frame(minHeight: showsDetails ? max(0, viewport.size.height - 16) : nil, alignment: .topLeading)
                        .id(Anchor.details)
                        below()
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, outerInset)
                    .padding(.top, headerMargins.top)
                    .padding(.bottom, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityIdentifier("swap-review-scroll")
                .onChange(of: showsDetails) {
                    if showsDetails {
                        scrollToNightDetails(scroller)
                    } else {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                            scroller.scrollTo(Anchor.summary, anchor: .top)
                        }
                    }
                }
            }
        }
    }

    private func scrollToNightDetails(_ scroller: ScrollViewProxy) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
            scroller.scrollTo(Anchor.details, anchor: .top)
        }
        if presentation.usesPreview { disclosureFocused = true }
    }

    private struct ExchangeSide {
        let side: SwapSide
        let receivingParent: CalendarMonthParent?
        let dates: SwapReviewDateLayout
        let columnWidth: CGFloat
        let count: Int
    }

    private func exchangeSides(width: CGFloat, includesYears: Bool) -> [ExchangeSide] {
        let nights = Dictionary(grouping: plan.nights, by: \.side)
        let dates = SwapReviewDateLayout.exchange(offered: nights[.cover, default: []].map(\.date),
                                                  requested: nights[.returnNights, default: []].map(\.date),
                                                  day: day, locale: locale, includesYears: includesYears,
                                                  availableWidth: width, scale: dateScale)
        // Return nights go to the requester. The plan preserves this direction for either viewer.
        return [SwapSide.returnNights, .cover].map { side in
            let selected = nights[side, default: []]
            let currentID = selected.first?.current.singleParent?.id
            let uniformCare = currentID != nil && selected.allSatisfy { $0.current.singleParent?.id == currentID }
            let receivingParent = uniformCare ? selected.first?.proposed : nil
            return ExchangeSide(side: side, receivingParent: receivingParent, dates: side == .cover ? dates.offered : dates.requested,
                                columnWidth: dates.columnWidth, count: selected.count)
        }
    }

    private func disclosureTitle(hasHiddenDates: Bool) -> String {
        if showsDetails {
            return presentation.usesPreview ? String(localized: "Hide all \(nightCount(plan.nights.count))") : String(localized: "Hide night details")
        }
        if presentation.usesPreview && !hasHiddenDates { return String(localized: "See night-by-night changes") }
        return String(localized: "View all \(nightCount(plan.nights.count))")
    }

    private func disclosureButton(_ title: String, chevron: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title)
                    .fixedSize(horizontal: false, vertical: true)
                if let chevron {
                    Image(systemName: chevron)
                        .font(.subheadline.weight(.semibold))
                        .accessibilityHidden(true)
                }
            }
            .font(presentation.usesPreview ? .body : .headline)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.tint)
    }

    private var exchangeDivider: some View {
        HStack(spacing: 10) {
            Rectangle().fill(.secondary).frame(height: 1).accessibilityHidden(true)
            Text("in exchange for").font(.subheadline)
                .multilineTextAlignment(.center).layoutPriority(1)
            Rectangle().fill(.secondary).frame(height: 1).accessibilityHidden(true)
        }
    }

    @ViewBuilder private func exchangeSide(_ side: ExchangeSide, includesYears: Bool,
                                           showNights: @escaping () -> Void) -> some View {
        if let owner = side.receivingParent {
            CaregiverAvatarRow(personID: owner.id, name: owner.name, size: reviewAvatarSize, alignment: .top) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(owner.name) gets \(nightCount(side.count))")
                        .font(.title2.bold())
                        .alignmentGuide(.top) { $0[VerticalAlignment.center] - reviewAvatarSize.diameter / 2 }
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier(side.side == .cover ? "swap-review-transfer-cover" : "swap-review-transfer-return")
                    SwapReviewDates(layout: side.dates, columnWidth: side.columnWidth, owner: owner)
                    let hidden = side.dates.hiddenNightCount
                    if hidden > 0 {
                        let title = hidden == 1 ? String(localized: "+1 more night") : String(localized: "+\(hidden) more nights")
                        let total = nightCount(plan.nights.count)
                        let spoken = hidden == 1 ? String(localized: "1 more night for \(owner.name). Show all \(total).")
                            : String(localized: "\(hidden) more nights for \(owner.name). Show all \(total).")
                        disclosureButton(title, action: showNights)
                            .accessibilityLabel(Text(spoken))
                            .accessibilityValue(showsDetails ? "Expanded" : "Collapsed")
                            .accessibilityIdentifier(side.side == .cover ? "swap-review-more-cover" : "swap-review-more-return")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            // A schedule update can split the selected children while a draft is open.
            // Show the recorded groups until the parent resolves the conflict.
            ForEach(plan.ranges(for: side.side)) { range in
                rangeRow(range, showsCurrent: true, includesYears: includesYears)
            }
        }
    }

    private func transferCard(_ side: SwapSide, plan: SwapReviewPlan, includesYears: Bool) -> some View {
        let ranges = plan.ranges(for: side)
        let mixedCare = Set(ranges.map { $0.current?.id }).count > 1
        let current = ranges.first?.current
        let proposed = ranges.first?.proposed
        let currentName = mixedCare ? "Varies by night" : current?.name ?? missingAssignment
        let proposedName = proposed?.name ?? missingAssignment
        return VStack(alignment: .leading, spacing: 0) {
            transferHeader(currentName, parent: mixedCare ? nil : current, proposedName, proposed: proposed)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(beforeHeading): \(currentName). \(afterHeading): \(proposedName).")
                .accessibilityIdentifier(side == .cover ? "swap-review-transfer-cover" : "swap-review-transfer-return")
                .padding(.vertical, 12)
            ForEach(ranges) { range in
                Divider()
                rangeRow(range, showsCurrent: mixedCare, includesYears: includesYears)
            }
        }
        .reviewCard()
    }

    private func transferHeader(_ currentName: String, parent: CalendarMonthParent?,
                                _ proposedName: String, proposed: CalendarMonthParent?) -> some View {
        let arrow = Image(systemName: "arrow.right").font(.headline).foregroundStyle(.secondary)
        return Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    caregiverColumn(beforeHeading, currentName, parent)
                    HStack(alignment: .lastTextBaseline, spacing: 8) {
                        arrow
                        caregiverColumn(afterHeading, proposedName, proposed)
                    }
                }
            } else {
                HStack(alignment: .lastTextBaseline, spacing: 12) {
                    caregiverColumn(beforeHeading, currentName, parent)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    arrow
                    caregiverColumn(afterHeading, proposedName, proposed)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func caregiverColumn(_ title: String, _ name: String, _ parent: CalendarMonthParent?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            ReviewCaregiver(name: name, parent: parent).font(.title3.bold())
        }
    }

    private func rangeRow(_ range: SwapReviewPlan.StayRange, showsCurrent: Bool, includesYears: Bool) -> some View {
        let date = day.swapDateRange(from: range.start, through: range.end, includingYear: includesYears, locale: locale)
        let weekdayStyle = Date.FormatStyle.dateTime.weekday(.abbreviated).locale(locale)
        let first = day.format(range.start, style: weekdayStyle)
        let weekdays = range.start == range.end ? first : first + "–" + day.format(range.end, style: weekdayStyle)
        let current = range.current?.name ?? missingAssignment
        let proposed = range.proposed?.name ?? missingAssignment
        let children = childIDs.filter(range.childIDs.contains).compactMap { childNames[$0] }.formatted(.list(type: .and).locale(locale))
        return VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    Text(date).font(.headline).fixedSize()
                    Spacer(minLength: 0)
                    Text(weekdays).foregroundStyle(.secondary).fixedSize()
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(date).font(.headline)
                    Text(weekdays).foregroundStyle(.secondary)
                }
            }
            if range.childIDs.count != childIDs.count {
                Text(children).font(.subheadline).foregroundStyle(.secondary)
            }
            if showsCurrent {
                Text(historical ? "\(beforeHeading) · \(current)" : String(localized: "Currently with \(current)"))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(date), \(weekdays). \(beforeHeading): \(current). \(afterHeading): \(proposed). For \(children).")
        .accessibilityIdentifier("swap-review-range-" + (showsCurrent ? range.id : day.key(range.start)))
    }

    private func nightTable(_ nights: [SwapReviewPlan.Night], includesYears: Bool, cardWidth: CGFloat) -> some View {
        let inset: CGFloat = 14
        let columnSpacing: CGFloat = 8
        let columnWidth = max(0, floor((cardWidth - 2 * (inset + columnSpacing)) / 3))
        return Group {
            if typeSize > .large || nights.contains(where: { $0.current.isSplit }) {
                nightRows(nights, includesYears: includesYears, columnWidth: nil, spacing: columnSpacing)
            } else {
                ViewThatFits(in: .horizontal) {
                    nightRows(nights, includesYears: includesYears, columnWidth: columnWidth, spacing: columnSpacing)
                    nightRows(nights, includesYears: includesYears, columnWidth: nil, spacing: columnSpacing)
                }
            }
        }
        .reviewCard(horizontalInset: inset)
    }

    private func nightRows(_ nights: [SwapReviewPlan.Night], includesYears: Bool, columnWidth: CGFloat?,
                           spacing: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let columnWidth {
                columns(Text("Date"), Text(tableBeforeHeading), Text(afterHeading), width: columnWidth, spacing: spacing)
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.vertical, 10)
                    .accessibilityHidden(true)
                Divider()
            }
            ForEach(nights) { night in
                let style = Date.FormatStyle.dateTime.weekday(.abbreviated).month(.abbreviated).day().locale(locale)
                let date = day.format(night.date, style: includesYears ? style.year() : style)
                let current = night.current.isSplit ? night.current.caregivers : night.current.singleParent?.name ?? missingAssignment
                let proposed = night.proposed?.name ?? missingAssignment
                let before = currentCaregivers(night.current).fontWeight(.regular)
                let after = ReviewCaregiver(name: proposed, parent: night.proposed).fontWeight(.semibold)
                Group {
                    if let columnWidth {
                        columns(Text(date), before, after, width: columnWidth, spacing: spacing)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(date).font(.headline)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(tableBeforeHeading).foregroundStyle(.secondary)
                                before
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(afterHeading).foregroundStyle(.secondary)
                                after
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.vertical, 9)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(day.fullDate(night.date)). \(tableBeforeHeading): \(current). \(afterHeading): \(proposed).")
                .accessibilityIdentifier("swap-review-" + night.id)
                if night.id != nights.last?.id { Divider() }
            }
        }
    }

    @ViewBuilder
    private func currentCaregivers(_ current: SwapSchedule.Night) -> some View {
        if current.isSplit {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(current.groups) { group in
                    VStack(alignment: .leading, spacing: 2) {
                        ReviewCaregiver(name: group.parent?.name ?? missingAssignment, parent: group.parent)
                        Text(group.children.formatted(.list(type: .and).locale(locale)))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        } else {
            ReviewCaregiver(name: current.singleParent?.name ?? missingAssignment, parent: current.singleParent)
        }
    }

    private func columns(_ date: Text, _ current: some View, _ proposed: some View,
                         width: CGFloat, spacing: CGFloat) -> some View {
        HStack(spacing: spacing) {
            date.fixedSize().frame(minWidth: width, alignment: .leading)
            current.fixedSize().frame(minWidth: width, alignment: .leading)
            proposed.fixedSize().frame(minWidth: width, alignment: .leading)
        }
    }

}

private struct ReviewCaregiver: View {
    let name: String
    let parent: CalendarMonthParent?
    var body: some View {
        if let parent {
            CaregiverAvatarRow(personID: parent.id, name: name) { Text(name) }
        } else {
            Text(name)
        }
    }
}

private extension View {
    func reviewCard(horizontalInset: CGFloat = 14, verticalInset: CGFloat = 3) -> some View {
        padding(.horizontal, horizontalInset)
            .padding(.vertical, verticalInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ModalSheetColors.card, in: .rect(cornerRadius: 15))
            .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(Color(uiColor: .separator), lineWidth: 0.5) }
    }
}
