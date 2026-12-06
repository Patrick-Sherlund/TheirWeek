import SwiftUI

/// A field sheet stages changes locally. A swipe, backdrop tap or Cancel discards the staging.
struct ScheduledHandoffFieldSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale
    @FocusState private var locationFocused: Bool
    let field: HandoffField
    let occurrence: ScheduledHandoff
    let related: [ScheduledHandoff]
    let counterID: String?
    let apply: (HandoffValues, [String]) -> Void
    @State private var values: HandoffValues
    @State private var selected: Set<String>
    @State private var visibleMonth: Date
    @State private var today = DevelopmentFixture.calendarNow
    @State private var time: Date
    @State private var measured: CGFloat
    @State private var footer: CGFloat = 72

    init(field: HandoffField, occurrence: ScheduledHandoff, values: HandoffValues,
         selected: [String], related: [ScheduledHandoff], counterID: String? = nil,
         apply: @escaping (HandoffValues, [String]) -> Void) {
        self.field = field
        self.occurrence = occurrence
        self.related = related
        self.counterID = counterID
        self.apply = apply
        _selected = State(initialValue: Set(selected))
        _values = State(initialValue: values)
        let day = FamilyDay(zone: occurrence.zone)
        let date = day.date(values.date) ?? DevelopmentFixture.calendarNow
        _visibleMonth = State(initialValue: day.calendar.dateInterval(of: .month, for: date)?.start ?? date)
        let now = DevelopmentFixture.calendarNow
        let fallbackMinute = day.calendar.component(.hour, from: now) * 60 + day.calendar.component(.minute, from: now)
        _time = State(initialValue: day.time(on: date, minute: values.minute ?? fallbackMinute))
        _measured = State(initialValue: field == .date ? 415 : field == .children ? 250 : 210)
    }

    private var day: FamilyDay { FamilyDay(zone: occurrence.zone) }
    private var title: String { field == .children ? "Children" : (occurrence.direction == .pickup ? "Pickup " : "Drop-off ") + field.rawValue }
    private var selectedIDs: [String] { occurrence.childIDs.filter { selected.contains($0) } }
    private var children: [FamilyRecord] { store.children.filter { selected.contains($0.id) } }

    var body: some View {
        let roster = store.children.filter { occurrence.childIDs.contains($0.id) }
        let issues = field == .children ? unavailableChildren(in: roster) : [:]
        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if field == .children {
                        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 10))
                        layout {
                            Text(currentReference).font(.subheadline).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button {
                                selected = Set(roster.map(\.id)).subtracting(issues.keys)
                            } label: {
                                Text("Select all").fixedSize(horizontal: true, vertical: false)
                                    .frame(minHeight: 44).contentShape(.rect)
                            }
                            .disabled(issues.count == roster.count)
                            .accessibilityIdentifier("handoff-select-all")
                        }
                    } else {
                        Text(currentReference).font(.subheadline).foregroundStyle(.secondary)
                    }
                    switch field {
                    case .date: dateEditor
                    case .time:
                        DatePicker(title, selection: $time, displayedComponents: .hourAndMinute)
                            .datePickerStyle(.wheel).labelsHidden().environment(\.timeZone, occurrence.zone)
                            .frame(maxWidth: .infinity)
                            .background(ModalSheetColors.card, in: .rect(cornerRadius: 14))
                            .accessibilityIdentifier("handoff-time-wheel")
                    case .location: locationEditor
                    case .children: childEditor(roster: roster, issues: issues)
                    case .actor: EmptyView()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 10)
                .onCalendarSheetHeightChange { measured = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if field != .children {
                    Button("Done", action: commit).buttonStyle(PrimaryAction())
                        .accessibilityIdentifier("handoff-field-done")
                        .padding(.horizontal, 20).padding(.vertical, 10)
                        .onCalendarSheetHeightChange { footer = $0 }
                }
            }
            .modalSheetPage()
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar(typeSize.isAccessibilitySize ? .hidden : .visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { leadingAction }.withoutSharedToolbarBackground()
                if field == .children {
                    ToolbarItem(placement: .topBarTrailing) { childDone }.withoutSharedToolbarBackground()
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        HStack { leadingAction; Spacer(); if field == .children { childDone } }
                    }
                    .padding(.horizontal, 20).padding(.vertical, 8)
                    .background(ModalSheetColors.surface)
                }
            }
        }
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.height(58 + measured + (field == .children ? 0 : footer)), .large])
        .presentationDragIndicator(.visible)
        .modalSheetSurface()
        .accessibilityAddTraits(.isModal)
        .modalSheetBackdrop { dismiss() }
        .accessibilityAction(.escape) { dismiss() }
    }

    private var leadingAction: some View {
        Button("Cancel") { dismiss() }.accessibilityIdentifier("handoff-field-cancel")
    }

    private var childDone: some View {
        Button("Done", action: commit).fontWeight(.semibold)
            .accessibilityIdentifier("handoff-field-done")
    }

    private func commit() {
        if field == .time {
            values.minute = day.calendar.component(.hour, from: time) * 60 + day.calendar.component(.minute, from: time)
        }
        if field == .location { values.location = values.location.trimmed }
        let visible = Set(store.children.map(\.id))
        apply(values, field == .children ? selectedIDs.filter(visible.contains) : selectedIDs)
        dismiss()
    }

    private var currentReference: String {
        let prefix = "Current " + occurrence.actionName + " · "
        switch field {
        case .children:
            return [day.handoffDate(occurrence.current.date), day.handoffTime(occurrence.current), occurrence.current.location]
                .filter { !$0.isEmpty }.joined(separator: " · ")
        case .date: return prefix + day.handoffDate(occurrence.current.date)
        case .time: return prefix + day.handoffTime(occurrence.current)
        case .location: return prefix + (occurrence.current.location.isEmpty ? "Not set" : occurrence.current.location)
        case .actor: return prefix + store.custodyName(occurrence.current.actorID)
        }
    }

    private func unavailableChildren(in roster: [FamilyRecord]) -> [String: String] {
        let schedule = CustodyTimeline(records: store.records, zone: store.familyZone)
        var reasons: [String: String] = [:]
        for child in roster {
            if !store.signedIn || store.role != "parent" {
                reasons[child.id] = "A parent can request a handoff change."
            } else if case .unavailable(let reason) = schedule.issue(for: occurrence, proposed: values,
                children: [child.id], excluding: counterID) {
                reasons[child.id] = reason
            }
        }
        return reasons
    }

    private func childEditor(roster: [FamilyRecord], issues: [String: String]) -> some View {
        return VStack(alignment: .leading, spacing: 10) {
            VStack(spacing: 0) {
                ForEach(roster) { child in
                    Button {
                        if !selected.insert(child.id).inserted { selected.remove(child.id) }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(store.handoffChildName(child)).foregroundStyle(.primary)
                                if let reason = issues[child.id] {
                                    Text(reason).font(.footnote).foregroundStyle(.secondary)
                                }
                            }.multilineTextAlignment(.leading)
                            Spacer(minLength: 6)
                            Image(systemName: selected.contains(child.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selected.contains(child.id) ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                                .accessibilityHidden(true)
                        }
                        .padding(.vertical, 4).frame(minHeight: 44).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(issues[child.id] != nil && !selected.contains(child.id))
                    .accessibilityAddTraits(selected.contains(child.id) ? .isSelected : [])
                    .accessibilityIdentifier("handoff-child-" + child.id)
                    if child.id != roster.last?.id { Divider() }
                }
            }
            .padding(.horizontal, 14).background(ModalSheetColors.card, in: .rect(cornerRadius: 14))
            ForEach(related.filter { $0.id != occurrence.id && $0.current.date == occurrence.current.date }) { other in
                let siblings = store.children.filter { other.childIDs.contains($0.id) && !occurrence.childIDs.contains($0.id) }
                if !siblings.isEmpty {
                    Text(otherHandoffSummary(other, siblings: siblings)).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func otherHandoffSummary(_ other: ScheduledHandoff, siblings: [FamilyRecord]) -> String {
        let names = siblings.map(store.handoffChildName).formatted(.list(type: .and))
        let civil = FamilyDay(zone: other.zone)
        if other.current.minute != occurrence.current.minute, other.current.minute != nil {
            return names + (siblings.count == 1 ? " has a " : " have a ") +
                civil.handoffTime(other.current) + " " + other.actionName + "."
        }
        return [names, other.transferLabel(store: store), other.current.location]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var savedPlaces: [String] {
        var places = [occurrence.current.location]
        for record in store.records {
            if record.kind == "event" {
                places.append(record.payload["location"] ?? "")
            } else if record.kind == "proposal", record.payload["status"] == "approved" {
                places.append(record.payload["location"] ?? "")
                if let cycle = CustodyCycle.decode(record.payload) {
                    places += [cycle.initialPickupLocation, cycle.handoffLocation].compactMap { $0 }
                }
            }
        }
        var unique = Set<String>()
        return places.map(\.trimmed).filter { !$0.isEmpty && unique.insert($0.lowercased()).inserted }
    }

    private var locationEditor: some View {
        VStack(alignment: .leading, spacing: 14) {
            WeekInput("Location", focus: $locationFocused) {
                HStack(spacing: 0) {
                    TextField("Add location", text: $values.location)
                        .focused($locationFocused).submitLabel(.done)
                        .onSubmit { locationFocused = false }
                        .accessibilityLabel("Location")
                        .accessibilityIdentifier("handoff-location-entry")
                    if !values.location.isEmpty {
                        Button { values.location = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                                .frame(width: 44, height: 44).contentShape(.rect)
                        }
                        .buttonStyle(.plain).accessibilityLabel("Clear location")
                    }
                }
                .frame(minHeight: 44)
                .accessibilityElement(children: .contain)
            }
            if !savedPlaces.isEmpty {
                Text("Places").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
                VStack(spacing: 0) {
                    ForEach(savedPlaces, id: \.self) { place in
                        Button {
                            values.location = place
                            locationFocused = false
                        } label: {
                            HStack {
                                Text(place).foregroundStyle(.primary)
                                Spacer()
                                if place == values.location {
                                    Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityHidden(true)
                                }
                            }
                            .multilineTextAlignment(.leading).padding(.vertical, 4)
                            .frame(minHeight: 44).contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(place == values.location ? .isSelected : [])
                        if place != savedPlaces.last { Divider() }
                    }
                }
                .padding(.horizontal, 14).background(ModalSheetColors.card, in: .rect(cornerRadius: 14))
            }
        }
    }

    private var dateEditor: some View {
        let timeline = CustodyTimeline(records: store.records, zone: store.familyZone)
        let roster = store.children.map(CustodySetupChild.init)
        let parents = CalendarMonthParent.family(in: store)
        let month = CalendarMonth(containing: visibleMonth, day: day, children: children.map(CustodySetupChild.init),
                                  familyChildren: roster, allChildren: selected.count == roster.count,
                                  records: [], filter: "Custody") { id, date in
            timeline.monthCustody(on: day.key(date), child: id)
        }
        return VStack(alignment: .leading, spacing: 12) {
            CalendarMonthCard(month: month, day: day, today: today, parents: parents,
                              selectedDate: day.date(values.date), showsCustody: true, moveMonth: { offset in
                if let newMonth = day.calendar.date(byAdding: .month, value: offset, to: visibleMonth) { visibleMonth = newMonth }
            }, openDay: { date in values.date = day.key(date) },
            handoffChildrenSummary: store.handoffChildren(selectedIDs))
            .refreshCalendarDate($today, in: day.calendar)
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text("Proposed " + occurrence.actionName).foregroundStyle(.secondary).fixedSize()
                    Spacer(minLength: 6)
                    Text(day.handoffDate(values.date)).fontWeight(.semibold).fixedSize()
                }
                VStack(alignment: .leading) {
                    Text("Proposed " + occurrence.actionName).foregroundStyle(.secondary)
                    Text(day.handoffDate(values.date)).fontWeight(.semibold)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("handoff-proposed-date")
            destinationCaregivers(parents: parents, timeline: timeline)
        }
    }

    @ViewBuilder private func destinationCaregivers(parents: [CalendarMonthParent], timeline: CustodyTimeline) -> some View {
        let owners = children.map { timeline.monthCustody(on: values.date, child: $0.id).overnightOwner }
        if Set(owners).count <= 1 {
            let owner = owners.first ?? nil
            caregiver(owner, prefix: "Scheduled with ", parents: parents)
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .trailing)
        } else {
            Divider()
            let columns = typeSize.isAccessibilitySize ? 1 : min(children.count, 2)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: columns),
                      alignment: .leading, spacing: 8) {
                ForEach(Array(children.enumerated()), id: \.element.id) { index, child in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(store.handoffChildName(child)).font(.caption).foregroundStyle(.secondary)
                        caregiver(owners[index], prefix: "With ", parents: parents).font(.subheadline.weight(.medium))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .leading) {
                        if columns == 2 && !index.isMultiple(of: 2) {
                            Rectangle().fill(Color(uiColor: .separator)).frame(width: 1 / displayScale)
                                .offset(x: -5).accessibilityHidden(true)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func caregiver(_ id: String?, prefix: String, parents: [CalendarMonthParent]) -> some View {
        let parent = parents.first { $0.id == id }
        return HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 3)
                .fill(parent.map { CalendarMonthParent.color(scheme: scheme, sage: $0.isSage, swatch: true) } ?? .secondary)
                .frame(width: 10, height: 10).accessibilityHidden(true)
            Text(id.map { prefix + store.custodyName($0) } ?? "No overnight scheduled")
        }
    }
}
