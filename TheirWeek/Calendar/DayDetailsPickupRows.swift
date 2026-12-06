import SwiftUI

/// Each line describes the confirmed transportation into the next stay for its own children.
struct DayDetailsPickupRows: View {
    let preview: FamilyStayPreview
    let next: CustodyStay
    let parents: [CalendarMonthParent]

    @Environment(AppStore.self) private var store
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var timeSize: CGFloat = 21

    private var day: FamilyDay { preview.current.days }
    private var now: Date { DevelopmentFixture.calendarNow }
    private var recipient: CalendarMonthParent? {
        parents.first { $0.id == next.parentID || $0.caregiverID == next.parentID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(preview.transportation, id: \.arrangement) { line in
                let members = preview.current.children.filter { line.childIDs.contains($0.id) }
                let children = members.count == preview.current.children.count ? nil
                    : members.map(\.firstName).formatted(.list(type: .and).locale(locale))
                switch line.arrangement {
                case .starts:
                    Text(line.text(day: day, now: now, locale: locale, children: children, name: name))
                        .font(.subheadline).foregroundStyle(.secondary)
                case let .handoff(key, instant, direction, driver, location):
                    if let date = instant ?? day.date(key) {
                        let past = instant.map { $0 < now } ?? (day.key(date) < day.key(now))
                        pickupRow(date: date, instant: instant, direction: direction,
                                  assignment: assignment(driver: driver, direction: direction, past: past),
                                  children: children, location: location, identifier: "stay-pickup-" + key)
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func name(_ id: String) -> String {
        CalendarMonthParent.name(for: id, in: parents, agreement: next.agreement, store: store)
    }

    private func assignment(driver: String?, direction: HandoffDirection, past: Bool) -> String {
        guard let driver else {
            return direction.unassignedDriverLabel(locale: locale)
        }
        let assignee = name(driver)
        if past {
            return direction == .pickup ? String(localized: "Scheduled pickup by \(assignee)", locale: locale)
                : String(localized: "Scheduled drop-off by \(assignee)", locale: locale)
        }
        return direction == .pickup ? String(localized: "\(assignee) picks up", locale: locale)
            : String(localized: "\(assignee) drops off", locale: locale)
    }

    private func pickupRow(date: Date, instant: Date?, direction: HandoffDirection,
                           assignment: String, children: String?, location: String, identifier: String) -> some View {
        let fullDate = day.format(date, style: .dateTime.weekday(.wide).month(.wide).day().year().locale(locale))
        let time = instant.map { day.format($0, style: .dateTime.hour().minute().locale(locale)) }
        let kind = direction == .pickup ? String(localized: "pickup", locale: locale) : String(localized: "drop-off", locale: locale)
        let missingTime = direction == .pickup ? String(localized: "Pickup time not set", locale: locale)
            : String(localized: "Drop-off time not set", locale: locale)
        let scope = children.map { String(localized: "For \($0)", locale: locale) }
        let place = location.isEmpty ? nil : location
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        return layout {
            PickupDateBadge(date: date, day: day, parent: recipient, placement: .dayDetails)
            VStack(alignment: .leading, spacing: 3) {
                if let time {
                    let clock = Text(time).font(.system(size: timeSize, weight: .bold)).monospacedDigit()
                        .foregroundStyle(.primary)
                    let label = Text(kind).font(.subheadline).foregroundStyle(.secondary)
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            clock
                            label
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading, spacing: 2) {
                            clock
                            label
                        }
                    }
                } else {
                    Text(missingTime).font(.headline)
                }
                Group {
                    Text(assignment)
                    if let scope { Text(scope) }
                    if let place { Text(place) }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([fullDate, time.map { "\($0) \(kind)" } ?? missingTime, assignment, scope, place]
            .compactMap { $0 }.joined(separator: ", "))
        .accessibilityIdentifier(identifier)
    }
}
