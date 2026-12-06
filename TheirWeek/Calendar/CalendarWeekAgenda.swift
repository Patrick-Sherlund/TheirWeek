import SwiftUI

extension CalendarWeek.OwnerGroup {
    func caregiver(in parents: [CalendarMonthParent]) -> CalendarMonthParent? {
        parents.first { $0.id == ownerID || $0.caregiverID == ownerID }
    }

    func overnightLabel(parentName: String?, includeChildren: Bool) -> String {
        let children = includeChildren ? names.filter { !$0.isEmpty }.formatted(.list(type: .and)) : ""
        if let parentName {
            return children.isEmpty ? String(localized: "\(parentName)’s night") : String(localized: "\(children) with \(parentName)")
        }
        return children.isEmpty ? String(localized: "Unassigned night") : String(localized: "\(children), unassigned night")
    }
}

struct CalendarWeekAgendaDay: View {
    let entry: CalendarWeek.Day
    let week: CalendarWeek
    let day: FamilyDay
    let parents: [CalendarMonthParent]
    let openDay: (String) -> Void
    let openEvent: (String, CalendarOccurrence) -> Void
    let openHandoff: (String, ScheduledHandoff) -> Void

    @Environment(AppStore.self) private var store
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale
    @ScaledMetric(relativeTo: .subheadline) private var timeWidth: CGFloat = 72
    private let columnGap: CGFloat = 8
    private let markerSize: CGFloat = 9
    private let markerSpacing: CGFloat = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if !entry.items.isEmpty {
                VStack(alignment: .leading, spacing: entry.hasEvents ? 3 : 0) {
                    ForEach(Array(entry.items.enumerated()), id: \.element.id) { index, item in
                        if !entry.hasEvents && index > 0 {
                            Divider()
                                .padding(.leading, typeSize.isAccessibilitySize ? 0 : timeWidth + columnGap)
                                .accessibilityHidden(true)
                        }
                        itemRow(item)
                    }
                }
                .padding(.top, entry.hasEvents ? 2 : 0)
            }
            Divider().padding(.top, entry.hasEvents ? 10 : 14).accessibilityHidden(true)
        }
        .backgroundPreferenceValue(EventConnector.self) { endpoints in
            if let marker = endpoints.markerBottom, let event = endpoints.eventBottom {
                GeometryReader { geometry in
                    let start = geometry[marker]
                    let end = geometry[event]
                    Path { line in
                        line.move(to: start)
                        line.addLine(to: CGPoint(x: start.x, y: end.y))
                    }
                    .stroke(Color(uiColor: .separator), lineWidth: 2)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 2)
        .padding(.top, 10)
    }

    private var header: some View {
        let overnights = entry.owners.map { group in
            let parent = group.caregiver(in: parents)
            let name = group.ownerID.map { parent?.name ?? store.caregiverDisplayName(for: $0) ?? String(localized: "Co-parent") }
            return (id: group.id, parent: parent, label: group.overnightLabel(parentName: name, includeChildren: entry.owners.count > 1))
        }
        return Button { openDay(entry.key) } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(day.shortDate(entry.date))
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.primary)
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(overnights, id: \.id) { night in
                        overnightLabel(night.label, parent: night.parent)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .multilineTextAlignment(.leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(day.fullDate(entry.date))
        .accessibilityValue(overnights.map(\.label).joined(separator: ". "))
        .accessibilityHint("Open day details")
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("week-heading-" + entry.key)
    }

    private func overnightLabel(_ text: String, parent: CalendarMonthParent?) -> some View {
        HStack(alignment: .top, spacing: markerSpacing) {
            CalendarWeekSwatch(parent: parent, size: markerSize)
                .anchorPreference(key: EventConnector.self, value: .bottom) { .init(markerBottom: $0) }
                .alignmentGuide(.top) { $0.height / 2 }
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .alignmentGuide(.top) { label in
                    // Removing the distance between baselines leaves the height of one line.
                    (label.height - (label[.lastTextBaseline] - label[.firstTextBaseline])) / 2
                }
        }
    }

    @ViewBuilder private func itemRow(_ item: CalendarWeek.Item) -> some View {
        switch item {
        case .event(let occurrence):
            eventRow(occurrence)
                .id(CalendarWeekEventAnchor(dateKey: entry.key, occurrenceID: occurrence.id))
        case .handoff(let handoff):
            let actor = handoff.caregiverName(handoff.current.actorID, store: store)
            let title = handoff.direction == .pickup ? String(localized: "\(actor) picks up") : String(localized: "\(actor) drops off")
            row(time: handoff.scheduledInstant.map { day.clock($0) } ?? String(localized: "Time not set"),
                title: title, details: [week.childLabel(for: handoff.childIDs), handoff.current.location],
                identifier: "week-handoff-" + entry.key + "-" + handoff.id) {
                openHandoff(entry.key, handoff)
            }
        }
    }

    private func eventRow(_ occurrence: CalendarOccurrence) -> some View {
        let title = occurrence.value.displayTitle
        let metadata = week.eventMetadata(occurrence, on: entry.date, locale: locale)
        return Button { openEvent(entry.key, occurrence) } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Text(metadata).font(.footnote).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.leading, markerSize + markerSpacing)
            .padding(.trailing, 3)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(metadata)")
        .accessibilityIdentifier("week-event-" + entry.key + "-" + occurrence.id)
        .anchorPreference(key: EventConnector.self, value: .bottom) { .init(eventBottom: $0) }
    }

    private func row(time: String, title: String, details: [String?], identifier: String,
                     action: @escaping () -> Void) -> some View {
        let metadata = details.compactMap { $0?.trimmed }.filter { !$0.isEmpty }.joined(separator: " · ")
        let clock = Text(time).font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
        let description = VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.body.weight(.semibold))
                .foregroundStyle(.primary)
            if !metadata.isEmpty {
                Text(metadata).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        return Button(action: action) {
            Group {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 3) {
                        clock
                        description
                    }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: columnGap) {
                        clock.frame(width: timeWidth, alignment: .leading)
                        description
                    }
                }
            }
            .multilineTextAlignment(.leading)
            .padding(.leading, entry.hasEvents ? markerSize + markerSpacing : 0)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel([time, title, metadata].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityIdentifier(identifier)
    }
}

private enum EventConnector: PreferenceKey {
    struct Endpoints {
        var markerBottom: Anchor<CGPoint>?
        var eventBottom: Anchor<CGPoint>?
    }

    static var defaultValue: Endpoints { Endpoints() }

    // In display order, the last caregiver dot leads into the events. Later
    // handoff rows do not extend the line past the final event.
    static func reduce(value: inout Endpoints, nextValue: () -> Endpoints) {
        let next = nextValue()
        if let marker = next.markerBottom { value.markerBottom = marker }
        if let event = next.eventBottom { value.eventBottom = event }
    }
}
