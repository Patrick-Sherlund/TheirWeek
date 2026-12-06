import SwiftUI

/// Child-specific occurrence references remain in the saved plan. The comparison
/// can share a card when every displayed part of both transfers is identical.
private struct OvernightTransfer: Hashable {
    let date: String
    let minute: Int?
    let zone: String
    let direction: String
    let actor: String
    let source: String?
    let destination: String
    let location: String

    init(_ term: OvernightHandoffTerm) {
        date = term.date
        minute = term.minute
        zone = term.zone
        direction = term.direction
        actor = term.actor
        source = term.source
        destination = term.destination
        location = term.location
    }

    var isDropoff: Bool { direction == "dropoff" }

    func time(in fallback: TimeZone) -> String? {
        let day = FamilyDay(zone: TimeZone(identifier: zone) ?? fallback)
        guard let minute, let date = day.date(date) else { return nil }
        return day.clock(day.time(on: date, minute: minute))
    }
}

private struct OvernightTransferGroup: Identifiable {
    struct Comparison: Hashable {
        let current: OvernightTransfer?
        let proposed: OvernightTransfer?
    }
    let id: Comparison
    var children: [String]
}

extension OvernightPlan {
    fileprivate var transferGroups: [OvernightTransferGroup] {
        let groups = Dictionary(grouping: handoffChanges) { change in
            OvernightTransferGroup.Comparison(current: change.current.map(OvernightTransfer.init), proposed: change.proposed.map(OvernightTransfer.init))
        }
        return groups.map { OvernightTransferGroup(id: $0.key, children: Set($0.value.map(\.childID)).sorted()) }.sorted {
            func order(_ group: OvernightTransferGroup) -> [String] {
                let terms = [group.id.current, group.id.proposed].compactMap { $0 }
                return [terms.map(\.date).min() ?? "", group.id.proposed?.date ?? "", group.id.current?.date ?? ""] +
                    terms.flatMap { [$0.direction, $0.actor, $0.zone, String($0.minute ?? -1), $0.location, $0.source ?? "", $0.destination] } + group.children
            }
            return order($0).lexicographicallyPrecedes(order($1))
        }
    }

    @MainActor func handoffPreview(in store: AppStore) -> String? {
        let groups = transferGroups
        guard let first = groups.first else { return nil }
        if groups.count > 1 { return "\(groups.count) handoffs would change." }
        guard let term = first.id.proposed ?? first.id.current else { return nil }
        let date = FamilyDay(zone: store.familyZone).handoffDate(term.date)
        let action = term.isDropoff ? "drop off" : "pick up"
        let name = store.caregiverDisplayName(for: term.actor) ?? "The caregiver"
        if first.id.proposed == nil { return name + " would no longer " + action + " " + date + "." }
        let time = term.time(in: store.familyZone).map { " at " + $0 } ?? ""
        return name + " would " + action + " " + date + time + "."
    }
}

struct OvernightReviewContent: View {
    @Environment(AppStore.self) private var store
    @Environment(\.locale) private var locale
    let plan: OvernightPlan
    let record: FamilyRecord
    var byline: String?
    var status: String?

    private var day: FamilyDay { FamilyDay(zone: store.familyZone) }
    private var before: String { record.payload["status"] == "pending" ? "Current" : "At the time" }
    private var after: String { record.payload["status"] == "approved" ? "Accepted" : "If accepted" }
    private func name(_ id: String?) -> String {
        ScheduleRequestScope.participantName(id, in: record, store: store) ?? "Caregiver"
    }
    private func children(_ ids: [String]) -> String {
        let orderedIDs = ScheduleRequestScope.childIDs(in: record)
        let names = ScheduleRequestScope.childNames(for: record, children: store.children)
        let named = Dictionary(zip(orderedIDs, names), uniquingKeysWith: { first, _ in first })
        let family = store.children.map(\.id)
        if ids.count > 1 && Set(ids) == Set(family) { return "All \(ids.count) children" }
        let ordered = family.filter(ids.contains) + ids.filter { !family.contains($0) }
        return ordered.compactMap { named[$0] }.formatted(.list(type: .and).locale(locale))
    }

    var body: some View {
        let groups = HandoffOvernightChange.grouped(plan.overnightChanges, day: day)
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Review overnight").font(.title.bold()).accessibilityAddTraits(.isHeader)
                Text(children(plan.childIDs)).foregroundStyle(.secondary).accessibilityIdentifier("schedule-request-children")
                if let byline {
                    let sender = ScheduleRequestScope.senderID(for: record)
                    CaregiverAvatarRow(personID: sender, name: name(sender), size: .compact) {
                        Text(byline).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                if let status { Text(status).font(.headline).accessibilityIdentifier("schedule-request-status") }
            }.padding(.bottom, 12)
            ForEach(groups, id: \.self) { group in
                VStack(alignment: .leading, spacing: 10) {
                    Text(group.dates.count == 1 ? "1 night" : "\(group.dates.count) nights").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                    Text(rangeLabel(group.dates)).font(.subheadline).foregroundStyle(.secondary)
                    if Set(group.childIDs) != Set(plan.childIDs) { Text(children(group.childIDs)).font(.subheadline).foregroundStyle(.secondary) }
                    Divider()
                    OvernightComparisonColumns(before: before, after: after) {
                        caregiver(group.current, caption: before)
                    } proposed: {
                        caregiver(group.proposed, caption: after)
                    }
                }.reviewCard()
            }
            if groups.contains(where: { $0.dates.count > 2 }) {
                DisclosureGroup("See night-by-night changes") {
                    ForEach(plan.dates, id: \.self) { key in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(rangeLabel([key])).font(.headline)
                            ForEach(groups.filter { $0.dates.contains(key) }, id: \.self) { group in
                                if Set(group.childIDs) != Set(plan.childIDs) {
                                    Text(children(group.childIDs)).font(.subheadline)
                                }
                                OvernightComparisonColumns(before: before, after: after) {
                                    caregiver(group.current, caption: before)
                                } proposed: {
                                    caregiver(group.proposed, caption: after)
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
                    }
                }.padding(.horizontal, 4).accessibilityIdentifier("overnight-night-by-night")
            }
            ForEach(plan.transferGroups) { group in transferCard(group) }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18).padding(.vertical, 18)
    }

    private func rangeLabel(_ dates: [String]) -> String {
        guard let first = dates.first, let last = dates.last else { return "" }
        let differentYears = first.prefix(4) != last.prefix(4) || Set(plan.dates.map { $0.prefix(4) }).count > 1
        let style = Date.FormatStyle.dateTime.weekday(.abbreviated).month(.abbreviated).day().locale(locale)
        return (first == last ? [first] : [first, last]).map { key in
            day.date(key).map { day.format($0, style: differentYears ? style.year() : style) } ?? key
        }.joined(separator: " – ")
    }

    private func caregiver(_ id: String, caption: String) -> some View {
        CaregiverAvatarRow(personID: id, name: name(id), size: .compact) { Text(name(id)).font(.headline) }
            .accessibilityElement(children: .ignore).accessibilityLabel(caption + ", " + name(id))
    }

    @ViewBuilder private func transferCard(_ group: OvernightTransferGroup) -> some View {
        let current = group.id.current
        let proposed = group.id.proposed
        if let transfer = proposed ?? current {
            let actorAndDirectionMatch = current == nil || proposed == nil || (current?.actor == proposed?.actor && current?.direction == proposed?.direction)
            VStack(alignment: .leading, spacing: 12) {
                if actorAndDirectionMatch {
                    CaregiverAvatarRow(personID: transfer.actor, name: name(transfer.actor), size: .primary) {
                        Text(name(transfer.actor) + (transfer.isDropoff ? " drops off" : " picks up")).font(.title3.bold())
                    }.accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
                } else { Text("Handoff change").font(.title3.bold()).accessibilityAddTraits(.isHeader) }
                if current == nil { Text(transfer.isDropoff ? "Added drop-off" : "Added pickup").font(.subheadline) }
                if proposed == nil { Text(transfer.isDropoff ? "Removed drop-off" : "Removed pickup").font(.subheadline) }
                if Set(group.children) != Set(plan.childIDs) { Text(children(group.children)).font(.subheadline).foregroundStyle(.secondary) }
                Divider()
                OvernightComparisonColumns(before: before, after: after) {
                    transferValue(current, caption: before, includeActor: !actorAndDirectionMatch)
                } proposed: {
                    transferValue(proposed, caption: after, includeActor: !actorAndDirectionMatch)
                }
            }.reviewCard()
        }
    }

    private func transferDescription(_ value: OvernightTransfer, caption: String, includeActor: Bool) -> String {
        var details = [caption, rangeLabel([value.date])]
        if includeActor { details.append(name(value.actor) + (value.isDropoff ? " drops off" : " picks up")) }
        if let time = value.time(in: store.familyZone) { details.append(time) }
        if value.actor != value.destination, value.actor != value.source {
            if let source = value.source { details.append("From " + name(source)) }
            details.append("To " + name(value.destination))
        }
        if !value.location.isEmpty { details.append(value.location) }
        return details.joined(separator: ", ")
    }

    @ViewBuilder private func transferValue(_ value: OvernightTransfer?, caption: String, includeActor: Bool) -> some View {
        if let value {
            VStack(alignment: .leading, spacing: 4) {
                if includeActor {
                    caregiver(value.actor, caption: caption)
                    Text(value.isDropoff ? "Drops off" : "Picks up").font(.subheadline)
                }
                Text(rangeLabel([value.date])).font(.headline)
                if let time = value.time(in: store.familyZone) { Text(time) }
                if value.actor != value.destination, value.actor != value.source {
                    let to = name(value.destination)
                    Text(value.source.map { "From " + name($0) + " to " + to } ?? "To " + to)
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                if !value.location.isEmpty { Text(value.location).font(.subheadline) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(transferDescription(value, caption: caption, includeActor: includeActor))
        } else { Text("No handoff").foregroundStyle(.secondary).accessibilityLabel(caption + ", no handoff") }
    }
}
