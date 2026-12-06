import SwiftUI

/// Both parents see the terms captured for this request, even after the schedule changes.
struct HandoffOvernightTerms {
    let record: FamilyRecord
    let current: HandoffValues
    let proposed: HandoffValues
    let day: FamilyDay
    let groups: [HandoffOvernightGroup]
    let isDropoff: Bool

    init?(record: FamilyRecord, zone: TimeZone) {
        guard let changes = HandoffOvernightChange.stored(in: record), !changes.isEmpty,
              let original = HandoffValues(proposal: record, current: true),
              let new = HandoffValues(proposal: record) else { return nil }
        self.record = record
        current = original
        proposed = new
        day = FamilyDay(zone: record.payload["handoffZone"].flatMap(TimeZone.init(identifier:)) ?? zone)
        groups = HandoffOvernightChange.grouped(changes, day: day)
        isDropoff = record.payload["direction"] == "dropoff"
    }

    var title: String { ScheduleRequestScope.typeName(for: record) }
}

struct HandoffOvernightReviewContent: View {
    let terms: HandoffOvernightTerms
    var byline: String?
    var bylinePerson: String?
    var status: String?
    @Environment(AppStore.self) private var store
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale

    private var before: String { terms.record.payload["status"] == "pending" ? String(localized: "Current") : String(localized: "At the time") }
    private var after: String { terms.record.payload["status"] == "approved" ? String(localized: "Accepted") : String(localized: "If accepted") }
    private var ids: [String] { ScheduleRequestScope.childIDs(in: terms.record) }

    private func children(_ subset: [String]) -> String {
        let names = ScheduleRequestScope.childNames(for: terms.record, children: store.children)
        return zip(ids, names).compactMap { subset.contains($0.0) ? $0.1 : nil }.formatted(.list(type: .and).locale(locale))
    }

    private func name(_ id: String?) -> String {
        ScheduleRequestScope.participantName(id, in: terms.record, store: store) ?? String(localized: "Caregiver")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(terms.title).font(.title.bold()).accessibilityAddTraits(.isHeader).accessibilityIdentifier("combined-handoff-heading")
                Text(children(ids)).foregroundStyle(.secondary).accessibilityIdentifier("combined-handoff-children")
                if let byline {
                    CaregiverAvatarRow(personID: bylinePerson, name: name(bylinePerson), size: .compact) {
                        Text(byline).font(.subheadline).foregroundStyle(.secondary)
                    }.padding(.top, 6).accessibilityElement(children: .combine)
                }
                if let status { Text(status).font(.headline).accessibilityIdentifier("schedule-request-status") }
            }
            .padding(.bottom, 10)
            ForEach(Array(terms.groups.enumerated()), id: \.offset) { index, group in
                nightCard(group, index: index)
            }
            transferCard
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 12)
    }

    private func nightCard(_ group: HandoffOvernightGroup, index: Int) -> some View {
        let day = terms.day
        let dates = group.dates.compactMap(day.date)
        let one = dates.count == 1
        let heading = one ? dates.map { day.format($0, style: .dateTime.weekday(.wide)) + " night" }.joined() : String(localized: "\(dates.count) nights")
        let label = one ? dates.map { day.format($0, style: .dateTime.month(.abbreviated).day()) }.joined() :
            [dates.first, dates.last].compactMap { $0 }.map(day.shortDate).joined(separator: " – ")
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(heading).font(.title3.bold()).accessibilityAddTraits(.isHeader).accessibilityIdentifier("combined-overnight-title-" + String(index))
                Text(label).font(.subheadline).foregroundStyle(.secondary).accessibilityIdentifier("combined-overnight-dates-" + String(index))
                if Set(group.childIDs) != Set(ids) { Text(children(group.childIDs)).font(.subheadline).foregroundStyle(.secondary) }
            }
            Divider()
            columns(before: before, after: after) {
                adult(group.current, caption: before)
            } proposed: {
                adult(group.proposed, caption: after)
            }
        }
        .reviewCard()
    }

    private var transferCard: some View {
        let old = terms.current
        let new = terms.proposed
        let counterpart = terms.record.payload[terms.isDropoff ? "destination" : "source"]
        let unchangedActor = old.actorID == new.actorID
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                if unchangedActor {
                    CaregiverAvatarRow(personID: old.actorID, name: name(old.actorID), size: .primary) {
                        Text(name(old.actorID) + (terms.isDropoff ? " drops off" : " picks up")).font(.title3.bold())
                    }
                    .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader).accessibilityIdentifier("combined-handoff-actor")
                } else {
                    Text(terms.isDropoff ? "Drop-off" : "Pickup").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                }
                if let counterpart {
                    Text((terms.isDropoff ? "With " : "From ") + name(counterpart)).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Divider()
            columns(before: before, after: after) {
                dateTime(old, caption: before, id: "combined-handoff-current-date")
            } proposed: {
                dateTime(new, caption: after, id: "combined-handoff-proposed-date")
            }
            if old.location != new.location || !old.location.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Text("Location").font(.subheadline).foregroundStyle(.secondary)
                    columns(before: typeSize.isAccessibilitySize ? before : nil, after: typeSize.isAccessibilitySize ? after : nil) {
                        location(old, caption: before, emphasized: false)
                    } proposed: {
                        location(new, caption: after, emphasized: old.location != new.location)
                    }
                }
            }
            if !unchangedActor {
                Divider()
                Text(terms.isDropoff ? "Drop-off by" : "Pickup by").font(.subheadline).foregroundStyle(.secondary)
                columns(before: before, after: after) { adult(old.actorID, caption: before) } proposed: { adult(new.actorID, caption: after) }
            }
        }
        .reviewCard()
    }

    private func adult(_ id: String, caption: String) -> some View {
        CaregiverAvatarRow(personID: id, name: name(id), size: .compact) { Text(name(id)).font(.headline) }
            .accessibilityElement(children: .ignore).accessibilityLabel(caption + ", " + name(id))
    }

    private func dateTime(_ value: HandoffValues, caption: String, id: String) -> some View {
        let date = terms.day.handoffDate(value.date)
        let time = terms.day.handoffTime(value)
        return VStack(alignment: .leading, spacing: 3) {
            Text(date).font(.headline)
            Text(time).font(.subheadline)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(caption + ", " + date + ", " + time)
        .accessibilityIdentifier(id)
    }

    private func location(_ value: HandoffValues, caption: String, emphasized: Bool) -> some View {
        let label = value.location.isEmpty ? String(localized: "Not set") : value.location
        return Text(label).fontWeight(emphasized ? .semibold : .regular).foregroundStyle(value.location.isEmpty ? .secondary : .primary)
            .accessibilityLabel(caption + ", " + String(localized: "Location") + ", " + label)
    }

    @ViewBuilder private func columns<A: View, B: View>(before: String?, after: String?, @ViewBuilder current: () -> A, @ViewBuilder proposed: () -> B) -> some View {
        OvernightComparisonColumns(before: before, after: after, current: current, proposed: proposed)
    }
}

struct OvernightComparisonColumns<A: View, B: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let before: String?
    let after: String?
    let current: A
    let proposed: B

    init(before: String?, after: String?, @ViewBuilder current: () -> A, @ViewBuilder proposed: () -> B) {
        self.before = before
        self.after = after
        self.current = current()
        self.proposed = proposed()
    }

    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 12) {
                column(before) { current }
                column(after) { proposed }
            }
        } else {
            let arrow = Image(systemName: "arrow.forward").imageScale(.small).foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                if let before, let after {
                    HStack(spacing: 10) {
                        Text(before).frame(maxWidth: .infinity, alignment: .leading)
                        arrow.hidden()
                        Text(after).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.subheadline).foregroundStyle(.secondary).accessibilityHidden(true)
                }
                HStack(spacing: 10) {
                    current.frame(maxWidth: .infinity, alignment: .leading)
                    arrow
                    proposed.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func column<V: View>(_ heading: String?, @ViewBuilder content: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let heading { Text(heading).font(.subheadline).foregroundStyle(.secondary).accessibilityHidden(true) }
            content()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    func reviewCard() -> some View {
        padding(15).frame(maxWidth: .infinity, alignment: .leading)
            .background(ModalSheetColors.card, in: .rect(cornerRadius: 15))
    }
}
