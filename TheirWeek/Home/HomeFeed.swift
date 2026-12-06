import SwiftUI

private let feedRowHorizontalInset: CGFloat = 13

struct HomeFeed: View {
    let snapshot: HomeSnapshot
    let now: Date
    let open: (HomeDestination) -> Void
    @Environment(AppStore.self) private var store
    @Environment(\.locale) private var locale

    var body: some View {
        let groups = requestGroups
        countedSection("Schedule requests", count: snapshot.requests.count, identifier: "home-view-all-requests",
                       fitsHeading: groups.first?.reviewer != nil, action: { open(.requests) }) {
            if snapshot.requests.isEmpty {
                quiet("No open requests")
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(groups) { group in
                        VStack(alignment: .leading, spacing: 7) {
                            if let reviewer = group.reviewer {
                                Text("Waiting for \(reviewer.name)")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .accessibilityAddTraits(.isHeader)
                                VStack(spacing: 12) {
                                    ForEach(group.rows) { item in
                                        if case .nightSwap(let swap, let unread) = item {
                                            HomeNightSwapRow(swap: swap, unread: unread) { open(.request(swap.id)) }
                                        }
                                    }
                                }
                            } else {
                                rows {
                                    ForEach(group.rows) { item in
                                        if case .standard(let record) = item {
                                            if item.id != group.rows.first?.id { rowDivider }
                                            request(record)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        countedSection("Events", count: snapshot.eligibleEvents.count, identifier: "home-view-all-events",
                       fitsHeading: true, action: { open(.events) }) {
            if snapshot.comingUp.isEmpty {
                quiet("No events in the next 7 days.")
            } else {
                VStack(spacing: 12) {
                    ForEach(snapshot.comingUp) { occurrence in
                        HomeEventCard(summary: HomeEventSummary(occurrence: occurrence, children: snapshot.children,
                                                               day: snapshot.day, now: now, locale: locale)) {
                            open(.event(occurrence))
                        }
                        .accessibilityIdentifier("home-event-" + occurrence.id)
                    }
                }
                .padding(.top, 4)
            }
        }
        section("Recent activity", link: {
            if snapshot.activity.count > 2 {
                sectionLink("View all", identifier: "home-view-all-activity", action: { open(.activity) })
                    .accessibilityLabel("View all recent activity")
            }
        }) {
            if snapshot.activity.isEmpty {
                quiet("No recent activity")
            } else {
                rows {
                    ForEach(snapshot.activity.prefix(2)) { item in
                        if item.id != snapshot.activity.first?.id { rowDivider }
                        HomeActivityRow(item: item, day: snapshot.day, now: now) {
                            switch item {
                            case .decision(let record, _): open(.request(record.id))
                            case .event(let occurrence, _): open(.event(occurrence))
                            }
                        }
                    }
                }
            }
        }
    }

    private func countedSection<Content: View>(_ title: LocalizedStringKey, count: Int, identifier: String,
                                               fitsHeading: Bool = false, action: @escaping () -> Void,
                                               @ViewBuilder content: () -> Content) -> some View {
        section(title, headingFont: .title2.weight(.medium), headingAlignment: .firstTextBaseline, link: {
            sectionLink("View all (\(count))", identifier: identifier, alignment: .top,
                        fitsHeading: fitsHeading, action: action)
        }, content: content)
    }

    private func section<Link: View, Content: View>(_ title: LocalizedStringKey,
                                                   headingFont: Font = .title3.bold(),
                                                   headingAlignment: VerticalAlignment = .center,
                                                   @ViewBuilder link: () -> Link = { EmptyView() },
                                                   @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: headingAlignment) {
                Text(title).font(headingFont).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                link()
            }
            content()
        }
    }

    @ViewBuilder private func sectionLink(_ title: LocalizedStringKey, identifier: String, alignment: Alignment = .center,
                                          fitsHeading: Bool = false, action: @escaping () -> Void) -> some View {
        let label = HStack(spacing: 4) {
            Text(title).font(.subheadline)
            HomeChevron()
        }
        let button = Button(action: action) {
            label.frame(minHeight: 44, alignment: fitsHeading ? .center : alignment)
                .contentShape(.rect)
        }
        .accessibilityIdentifier(identifier)
        if fitsHeading {
            // Size the first row to its visible labels. Its link still gets the full 44 pt touch target.
            label.hidden().accessibilityHidden(true).overlay { button.fixedSize() }
        } else {
            button
        }
    }

    private func rows<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0, content: content)
            .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 16))
    }

    private var rowDivider: some View { Divider().padding(.leading, 56).padding(.trailing, 12) }

    private func quiet(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 3)
    }

    private var requestGroups: [HomeRequestGroup] {
        var groups = [HomeRequestGroup]()
        var reviewerIndices = [String: Int]()
        for record in snapshot.requests.prefix(2) {
            if record.payload["type"] == "swap",
               let swap = HomeNightSwap(record: record, parents: ScheduleRequestScope.participants(for: record, store: store),
                                        children: snapshot.children, day: snapshot.day, now: now, locale: locale) {
                let reviewer = swap.reviewer.parent
                let item = HomeRequestGroup.Row.nightSwap(swap, unread: store.isHomeRequestUnread(record))
                if let index = reviewerIndices[reviewer.id] {
                    groups[index].rows.append(item)
                } else {
                    reviewerIndices[reviewer.id] = groups.count
                    groups.append(HomeRequestGroup(id: record.id, reviewer: reviewer, rows: [item]))
                }
            } else if let last = groups.indices.last, groups[last].reviewer == nil {
                groups[last].rows.append(.standard(record))
            } else {
                groups.append(HomeRequestGroup(id: record.id, reviewer: nil, rows: [.standard(record)]))
            }
        }
        return groups
    }

    private func request(_ record: FamilyRecord) -> some View {
        let parents = CalendarMonthParent.family(in: store)
        let direction = ScheduleRequestScope.direction(for: record, accountID: store.accountID, parents: parents)
        let id = direction.isIncoming ? ScheduleRequestScope.senderID(for: record) : ScheduleRequestScope.recipientID(for: record, parents: parents)
        let name = ScheduleRequestScope.participantName(id, in: record, store: store) ?? "Co-parent"
        let byline = direction.isIncoming ? String(localized: "From \(name)", locale: locale) : String(localized: "Waiting for \(name)", locale: locale)
        let review = store.initialRotationReview(containingRecord: record.id)
        let ids = review?.childIDs ?? ScheduleRequestScope.childIDs(in: record)
        let children = homeChildNames(ids, family: snapshot.children, locale: locale)
        let type = review == nil ? ScheduleRequestScope.typeName(for: record) : String(localized: "Initial schedule", locale: locale)
        let date = ScheduleRequestScope.dateSummary(for: record, day: snapshot.day, locale: locale)
        let title = [type, date].filter { !$0.isEmpty }.joined(separator: " · ")
        let subtitle = [byline, children].filter { !$0.isEmpty }.joined(separator: " · ")
        let unread = store.isHomeRequestUnread(record)
        let action = direction.isIncoming ? String(localized: "Review", locale: locale) : ""
        return HomeFeedRow(title: title, subtitle: subtitle, trailing: action, review: direction.isIncoming, unread: unread,
                           action: { open(.request(record.id)) }) {
            CaregiverAvatarRow(personID: id, name: name, size: .primary) { EmptyView() }
        }
        .accessibilityIdentifier("home-request-" + record.id)
    }

}

struct HomeEventCard: View {
    let summary: HomeEventSummary
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.isOnModalSheet) private var onSheet
    @ScaledMetric(relativeTo: .footnote) private var secondarySize: CGFloat = 13.5

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: "calendar")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.tint)
                    .frame(width: 27, height: 27)
                    .background(.tint.opacity(0.16), in: .rect(cornerRadius: 7))
                    .accessibilityHidden(true)
                Group {
                    if typeSize >= .xxLarge {
                        stacked
                    } else {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 10) {
                                description
                                Spacer(minLength: 0)
                                timing(alignment: .trailing)
                            }
                            stacked
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HomeChevron().foregroundStyle(.secondary)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .frame(minHeight: 58)
            .background(onSheet ? ModalSheetColors.card : Color(uiColor: .secondarySystemBackground),
                        in: .rect(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(Color(uiColor: .separator).opacity(0.45), lineWidth: 0.5)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .contentShape(.rect(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .accessibilityLabel([summary.title, summary.audience, summary.timing, summary.timingDetail]
            .compactMap { $0 }.joined(separator: ", "))
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: 6) {
            description
            timing(alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var description: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(summary.title).font(.headline)
            if let audience = summary.audience {
                Text(audience).font(.system(size: secondarySize)).foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.leading)
    }

    private func timing(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 3) {
            Text(summary.timing).fontWeight(.medium)
            if let detail = summary.timingDetail {
                Text(verbatim: detail.replacingOccurrences(of: " ", with: "\u{00A0}"))
                    .foregroundStyle(.secondary)
            }
        }
        .font(.system(size: secondarySize))
        .multilineTextAlignment(alignment == .trailing ? .trailing : .leading)
    }
}

private struct HomeRequestGroup: Identifiable {
    enum Row: Identifiable {
        case nightSwap(HomeNightSwap, unread: Bool)
        case standard(FamilyRecord)

        var id: String {
            switch self {
            case .nightSwap(let swap, _): swap.id
            case .standard(let record): record.id
            }
        }
    }

    let id: String
    let reviewer: CalendarMonthParent?
    var rows: [Row]
}

struct HomeActivityRow: View {
    let item: HomeActivity
    let day: FamilyDay
    let now: Date
    let action: () -> Void
    @Environment(AppStore.self) private var store
    @Environment(\.locale) private var locale
    @Environment(Appearance.self) private var appearance
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let time = day.homeDate(item.date, relativeTo: now, locale: locale) + " · " +
            day.format(item.date, style: .dateTime.hour().minute().locale(locale))
        switch item {
        case .event(let occurrence, _):
            let record = occurrence.record
            let actor = ScheduleRequestScope.participantName(record.author, in: record, store: store)
            let title = actor.map { String(localized: "\($0) added \(occurrence.value.displayTitle)", locale: locale) }
                ?? String(localized: "Added \(occurrence.value.displayTitle)", locale: locale)
            HomeFeedRow(title: title, subtitle: time, action: action) {
                HomeFeedIcon(symbol: "calendar.badge.plus", color: .secondary)
            }
            .accessibilityIdentifier("home-activity-" + record.id)
        case .decision(let record, _):
            let outcome = record.payload["status"].flatMap(ScheduleHistoryOutcome.init(rawValue:))
            // A membership change can withdraw a request automatically. The receipt
            // has no decision-maker field for distinguishing that from a sender tap.
            let actorID = outcome == .withdrawn ? nil : ScheduleRequestScope.recordedRecipientID(for: record)
            let actor = ScheduleRequestScope.participantName(actorID, in: record, store: store)
            let subject = ScheduleRequestScope.typeName(for: record).localizedLowercase
            let title: String = switch (actor, outcome) {
            case let (.some(name), .accepted) where ScheduleRequestType(record: record) == .overnight:
                String(localized: "\(name) accepted an overnight change", locale: locale)
            case let (.some(name), .declined) where ScheduleRequestType(record: record) == .overnight:
                String(localized: "\(name) declined an overnight change", locale: locale)
            case let (.some(name), .accepted): String(localized: "\(name) accepted a \(subject)", locale: locale)
            case let (.some(name), .declined): String(localized: "\(name) declined a \(subject)", locale: locale)
            case (_, .withdrawn): String(localized: "\(ScheduleRequestScope.typeName(for: record)) withdrawn", locale: locale)
            default: [ScheduleRequestScope.typeName(for: record), outcome?.title].compactMap { $0 }.joined(separator: " · ")
            }
            HomeFeedRow(title: title, subtitle: time, action: action) {
                HomeFeedIcon(symbol: outcome == .accepted ? "checkmark.circle" : "arrow.uturn.backward.circle",
                             color: appearance.tint(for: scheme))
            }
            .accessibilityIdentifier("home-activity-" + record.id)
        }
    }
}

private struct HomeFeedIcon: View {
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.body.weight(.medium))
            .foregroundStyle(color)
            .frame(width: 32, height: 32)
            .background(color.opacity(0.16), in: .rect(cornerRadius: 9))
            .accessibilityHidden(true)
    }
}

private struct HomeFeedRow<Leading: View>: View {
    let title: String
    let subtitle: String
    var trailing = ""
    var review = false
    var unread = false
    let action: () -> Void
    @ViewBuilder let leading: () -> Leading
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                leading()
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold))
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        if unread {
                            Circle().fill(.tint).frame(width: 6, height: 6).accessibilityHidden(true)
                        }
                        Text(subtitle).font(.footnote).foregroundStyle(.secondary)
                    }
                    if typeSize.isAccessibilitySize && !trailing.isEmpty { actionText }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 4) {
                    if !typeSize.isAccessibilitySize && !trailing.isEmpty { actionText }
                    HomeChevron().foregroundStyle(review ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                }
            }
            .padding(.horizontal, feedRowHorizontalInset).padding(.vertical, 9)
            .frame(minHeight: 59)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel([title, subtitle, trailing].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityValue(unread ? Text("Unread") : Text(""))
    }

    private var actionText: some View {
        Text(trailing).font(.subheadline)
            .foregroundStyle(review ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
    }
}
