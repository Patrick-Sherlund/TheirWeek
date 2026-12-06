import SwiftUI

extension ScheduledHandoff {
    var actionName: String { direction == .pickup ? "pickup" : "drop-off" }
    var actorLabel: String { direction == .pickup ? "Pickup by" : "Drop-off by" }

    @MainActor func caregiverName(_ id: String, store: AppStore) -> String {
        if let name = store.caregiverDisplayName(for: id) { return name }
        let sources = [acceptedEditID].compactMap { $0 } + references.values.sorted()
        for reference in sources {
            if let record = store.records.first(where: { $0.id == reference }),
               let name = ScheduleRequestScope.participantName(id, in: record, store: store) { return name }
        }
        return "Caregiver"
    }

    @MainActor func transferLabel(store: AppStore) -> String {
        let actor = caregiverName(current.actorID, store: store)
        var label = actor + (direction == .pickup ? " picks up" : " drops off")
        if let counterpartID {
            label += (direction == .pickup ? " from " : " with ") + caregiverName(counterpartID, store: store)
        }
        return label
    }
}

extension FamilyDay {
    func handoffDate(_ key: String) -> String {
        date(key).map(shortDate) ?? key
    }

    func handoffTime(_ value: HandoffValues) -> String {
        guard let minute = value.minute, let date = date(value.date) else { return "Time not set" }
        return clock(time(on: date, minute: minute))
    }
}

extension AppStore {
    func handoffChildName(_ child: FamilyRecord) -> String {
        child.childPickerName(in: children)
    }

    func handoffChildren(_ ids: [String], summarizeFamily: Bool = true) -> String {
        let selected = children.filter { ids.contains($0.id) }
        if selected.isEmpty { return "Select children" }
        if summarizeFamily, selected.count > 1, selected.count == children.count { return "All \(selected.count) children" }
        return selected.map(handoffChildName).formatted(.list(type: .and))
    }

    func handoffOvernightSummary(_ ids: [String], date: Date, day: FamilyDay, timeline: CustodyTimeline) -> String {
        let selected = children.filter { ids.contains($0.id) }
        let groups = Dictionary(grouping: selected) { timeline.monthCustody(on: day.key(date), child: $0.id).overnightOwner }
        let weekday = day.format(date, style: .dateTime.weekday(.wide))
        return groups.values.sorted { $0[0].id < $1[0].id }.map { group in
            let names = group.map(handoffChildName).formatted(.list(type: .and))
            let title = group.count > 1 && group.count == children.count ? "The children" : names
            if let owner = timeline.monthCustody(on: day.key(date), child: group[0].id).overnightOwner {
                return title + (group.count == 1 ? " spends " : " spend ") + weekday + " night with " + custodyName(owner) + "."
            }
            return "No overnight is scheduled for " + names + " on " + weekday + "."
        }.joined(separator: " ")
    }
}

struct ScheduledHandoffChooser: View {
    @Environment(AppStore.self) private var store
    let handoffs: [ScheduledHandoff]
    let nextHandoffs: [ScheduledHandoff]
    let otherBoundaries: [ScheduledHandoff]
    let childIDs: [String]
    let originDate: Date
    let day: FamilyDay
    let stayContext: Bool
    let backTitle: LocalizedStringKey
    var reason: String?
    let back: () -> Void
    let close: () -> Void
    let choose: (ScheduledHandoff) -> Void
    let swap: () -> Void
    let overnight: () -> Void
    let contentHeight: (CGFloat) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                SwapRequestTypePicker(canChooseOvernight: !childIDs.isEmpty, selectedIndex: 2, swap: swap, overnight: overnight, pickup: {})
                if let reason { Text(reason).font(.subheadline).foregroundStyle(.secondary) }
                if handoffs.isEmpty {
                    if stayContext {
                        Text("No scheduled pickup or drop-off for this stay.").font(.headline)
                    } else {
                        Text("No pickup or drop-off on \(day.shortDate(originDate)).")
                            .font(.headline)
                            .accessibilityIdentifier("handoff-empty-day")
                        sectionHeading("Next handoff")
                        if nextHandoffs.isEmpty {
                            Text("No upcoming pickup or drop-off for the selected children.")
                                .foregroundStyle(.secondary)
                        } else {
                            rows(nextHandoffs, prefix: "handoff-next-", showLocation: nextHandoffs.count > 1)
                        }
                        if !otherBoundaries.isEmpty {
                            sectionHeading("Other handoffs this stay")
                            rows(otherBoundaries, prefix: "handoff-other-")
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Choose a handoff").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                        if !stayContext { Text(day.format(originDate, style: .dateTime.weekday(.wide).month(.wide).day())).font(.subheadline).foregroundStyle(.secondary) }
                    }
                    rows(handoffs, prefix: "handoff-choice-", sameDay: !stayContext && handoffs.allSatisfy { $0.current.date == day.key(originDate) })
                }
            }
            .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onCalendarSheetHeightChange(contentHeight)
        }
        .scrollBounceBehavior(.basedOnSize)
        .swapNavigation(title: "Adjust schedule", backTitle: backTitle, backAction: back, close: close)
    }

    private func sectionHeading(_ title: LocalizedStringKey) -> some View {
        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }

    private func rows(_ items: [ScheduledHandoff], prefix: String, sameDay: Bool = false, showLocation: Bool = true) -> some View {
        ForEach(Array(items.enumerated()), id: \.element.id) { index, handoff in
            Button { choose(handoff) } label: { choice(handoff, sameDay: sameDay, showLocation: showLocation) }
                .buttonStyle(.plain).accessibilityIdentifier(prefix + String(index))
        }
    }

    private func choice(_ item: ScheduledHandoff, sameDay: Bool, showLocation: Bool) -> some View {
        let actor = item.caregiverName(item.current.actorID, store: store)
        let children = store.handoffChildren(item.childIDs.filter { childIDs.contains($0) })
        let date = FamilyDay(zone: item.zone)
        let time = date.handoffTime(item.current)
        let place = showLocation ? item.current.location : ""
        let transfer = item.transferLabel(store: store)
        let detail = sameDay ? [time, place] : [place, children]
        return HStack(spacing: 8) {
            CaregiverAvatarRow(personID: item.current.actorID, name: actor, size: .primary) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(sameDay ? children : transfer).font(.headline).foregroundStyle(.primary)
                    Text(sameDay ? transfer : date.handoffDate(item.current.date) + " · " + time)
                    Text(detail.filter { !$0.isEmpty }.joined(separator: " · "))
                }
                .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            SwapChevron()
        }
        .multilineTextAlignment(.leading).padding(14)
        .background(ModalSheetColors.card, in: .rect(cornerRadius: 14)).contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

enum HandoffField: String, Identifiable, CaseIterable {
    case date, time, location, actor, children
    var id: Self { self }

    func label(for handoff: ScheduledHandoff) -> String {
        switch self {
        case .date: "Date"
        case .time: "Time"
        case .location: "Location"
        case .actor: handoff.actorLabel
        case .children: "Children"
        }
    }
}

struct HandoffEditorDraft: Equatable {
    let proposed: HandoffValues
    let childIDs: [String]
    let request: FamilyRecord
}

struct ScheduledHandoffEditor: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalSize
    @Environment(\.locale) private var locale
    let occurrence: ScheduledHandoff
    let related: [ScheduledHandoff]
    let backTitle: LocalizedStringKey
    let back: () -> Void
    let close: () -> Void
    let setReviewExpanded: ((Bool) -> Void)?
    let regroup: ((String, [String], String) -> Void)?
    let counter: FamilyRecord?
    let onDraftChange: ((HandoffEditorDraft) -> Void)?
    let contentHeight: ((CGFloat) -> Void)?
    let onSent: (FamilyRecord) -> Void
    @State private var childIDs: [String]
    @State private var proposed: HandoffValues
    @State private var request: FamilyRecord
    @State private var field: HandoffField?
    @State private var saving = false
    @State private var reviewing = false
    @State private var reviewedRequest: FamilyRecord?
    @State private var hasInitialSelection: Bool
    @State private var sendError: String?
    @State private var bodyHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0

    init(occurrence: ScheduledHandoff, preselected: [String], related: [ScheduledHandoff],
         backTitle: LocalizedStringKey, back: @escaping () -> Void, close: @escaping () -> Void,
         setReviewExpanded: ((Bool) -> Void)? = nil, regroup: ((String, [String], String) -> Void)? = nil,
         counter: FamilyRecord? = nil,
         draft: HandoffEditorDraft? = nil, onDraftChange: ((HandoffEditorDraft) -> Void)? = nil,
         contentHeight: ((CGFloat) -> Void)? = nil, onSent: @escaping (FamilyRecord) -> Void) {
        self.occurrence = occurrence
        self.related = related
        self.backTitle = backTitle
        self.back = back
        self.close = close
        self.setReviewExpanded = setReviewExpanded
        self.regroup = regroup
        self.counter = counter
        self.onDraftChange = onDraftChange
        self.contentHeight = contentHeight
        self.onSent = onSent
        _childIDs = State(initialValue: draft?.childIDs ?? occurrence.childIDs.filter { preselected.contains($0) })
        _request = State(initialValue: draft?.request ?? counter ?? FamilyRecord(kind: "proposal", payload: [:]))
        _proposed = State(initialValue: draft?.proposed ?? counter.flatMap { HandoffValues(proposal: $0) } ?? occurrence.current)
        _hasInitialSelection = State(initialValue: draft != nil || counter != nil)
    }

    private var draft: HandoffEditorDraft { .init(proposed: proposed, childIDs: childIDs, request: request) }
    private var day: FamilyDay { FamilyDay(zone: occurrence.zone) }
    private var timeline: CustodyTimeline { CustodyTimeline(records: store.records, zone: store.familyZone) }
    private enum Assessment {
        case valid([HandoffOvernightChange])
        case blocked(String)
    }

    private var assessment: Assessment {
        if let counter {
            guard let live = store.records.first(where: { $0.id == counter.id && $0.kind == "proposal" }),
                  live.payload["status"] == "pending", live.revision == counter.revision else {
                return .blocked("This request has changed. Review its current status.")
            }
            guard live.payload["baseRevision"].flatMap(Int.init) == store.approvedRevision else {
                return .blocked("The approved schedule has changed. Review it before sending a new request.")
            }
        }
        guard !childIDs.isEmpty else { return .valid([]) }
        guard Set(childIDs).isSubset(of: Set(store.children.map(\.id))) else {
            return .blocked("The children on this handoff have changed. Reopen it to review the current details.")
        }
        guard actorOptions.contains(where: { $0.value == proposed.actorID }) else {
            return .blocked("Choose an available adult to handle this " + occurrence.actionName + ".")
        }
        let schedule = timeline
        do {
            return .valid(try schedule.handoffOvernightChanges(for: occurrence, proposed: proposed, children: childIDs, excluding: counter?.id))
        } catch {
            let reason = error.localizedDescription
            let affected = childIDs.filter { child in
                do {
                    _ = try schedule.handoffOvernightChanges(for: occurrence, proposed: proposed, children: [child], excluding: counter?.id)
                    return false
                } catch { return error.localizedDescription == reason }
            }
            if !affected.isEmpty, affected.count < childIDs.count {
                return .blocked(store.handoffChildren(affected, summarizeFamily: false) + " · " + reason)
            }
            return .blocked(reason)
        }
    }

    private var noSharedOccurrence: Bool {
        guard regroup != nil, childIDs.count > 1 else { return false }
        return !related.contains { row in
            childIDs.allSatisfy { row.references[$0] == occurrence.references[$0] && row.childIDs.contains($0) }
        }
    }

    private var hasRequestPermission: Bool { store.signedIn && store.role == "parent" && store.coParentID != nil }

    private var connectionProblem: String? {
        if !hasRequestPermission { return "Connect a co-parent to send a request." }
        return store.online ? nil : "Reconnect to send this request."
    }

    var body: some View {
        let evaluation = assessment
        let warning = overnightWarning(for: evaluation)
        let scrollWarning = typeSize.isAccessibilitySize || verticalSize == .compact || (warning?.ranges.count ?? 0) > 1
        let pickupOnly = if case .valid(let changes) = evaluation { changes.isEmpty } else { false }
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Change " + occurrence.actionName).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    CaregiverAvatarRow(personID: occurrence.current.actorID,
                                       name: occurrence.caregiverName(occurrence.current.actorID, store: store), size: .primary) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(occurrence.transferLabel(store: store)).font(.headline)
                            Text(day.handoffDate(occurrence.current.date) + " · " + day.handoffTime(occurrence.current))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("handoff-summary")
                    childrenControl
                    comparison
                    ordinaryFeedback(evaluation)
                    if let error = sendError ?? connectionProblem {
                        Text(error).font(.subheadline).accessibilityIdentifier("handoff-send-error")
                    }
                    if scrollWarning, let warning { warning.card }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 10)
                .onCalendarSheetHeightChange { bodyHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            VStack(spacing: 10) {
                if let warning {
                    if !scrollWarning { warning.card }
                    Button("Review \(warning.nights)") { openReview(warning.changes) }
                        .buttonStyle(PrimaryAction(accent: .blue)).accessibilityIdentifier("handoff-change-nights")
                } else {
                    Button(sendError == nil ? (store.coParentID.map { "Send request to " + store.custodyName($0) } ?? "Send request") : "Retry sending request") {
                        Task { await sendPickupOnly() }
                    }
                    .buttonStyle(PrimaryAction()).accessibilityIdentifier("handoff-send")
                    .disabled(connectionProblem != nil || !pickupOnly || childIDs.isEmpty || proposed == occurrence.current)
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 10)
            .onCalendarSheetHeightChange { footerHeight = $0 }
            .confirmationActionBar()
        }
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .swapNavigation(title: "Adjust schedule", backTitle: backTitle, sending: saving, backAction: back, close: close)
        .onChange(of: bodyHeight + footerHeight) { _, height in
            if !reviewing, bodyHeight > 0, footerHeight > 0 { contentHeight?(height) }
        }
        .onAppear {
            guard !hasInitialSelection else { return }
            hasInitialSelection = true
            let schedule = timeline
            let available = childIDs.filter { schedule.issue(for: occurrence, proposed: occurrence.current, children: [$0]) == nil }
            if !available.isEmpty { childIDs = available }
        }
        .onChange(of: draft) { old, new in
            if old.proposed != new.proposed || old.childIDs != new.childIDs { sendError = nil }
            onDraftChange?(new)
        }
        .navigationDestination(isPresented: $reviewing) {
            if let snapshot = reviewedRequest, let terms = HandoffOvernightTerms(record: snapshot, zone: store.familyZone) {
                combinedReview(terms, evaluation: evaluation)
            }
        }
        .onChange(of: reviewing) { _, open in
            setReviewExpanded?(open)
            if !open { sendError = nil }
        }
        .onChange(of: noSharedOccurrence, initial: true) { _, changed in
            guard changed, !saving, case .blocked(let reason) = evaluation else { return }
            field = nil
            reviewing = false
            regroup?(occurrence.current.date, childIDs, reason)
        }
        .sheet(item: $field) { field in
            ScheduledHandoffFieldSheet(field: field, occurrence: occurrence, values: proposed, selected: childIDs,
                                       related: related, counterID: counter?.id) { value, selected in
                proposed = value
                childIDs = selected
            }
        }
    }

    private var childrenControl: some View {
        let single = occurrence.childIDs.count == 1
        let row = HStack(spacing: 8) {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    Text(single ? "Child" : "Children").font(.headline)
                    Text(store.handoffChildren(childIDs))
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            } else {
                Text(single ? "Child" : "Children")
                Spacer(minLength: 6)
                Text(store.handoffChildren(childIDs)).multilineTextAlignment(.trailing)
            }
            if !single { SwapChevron() }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .frame(minHeight: 48).background(ModalSheetColors.card, in: .rect(cornerRadius: 14)).contentShape(.rect)
        return Group {
            if single { row.accessibilityElement(children: .combine) }
            else { Button { field = .children } label: { row }.buttonStyle(.plain) }
        }.accessibilityIdentifier("handoff-children")
    }

    private var comparison: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !typeSize.isAccessibilitySize {
                HStack(spacing: 12) {
                    Text("Current " + occurrence.actionName).frame(maxWidth: .infinity, alignment: .leading)
                    Text("Proposed " + occurrence.actionName).frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.subheadline.weight(.semibold)).padding(.vertical, 12)
                Divider()
            }
            ForEach([HandoffField.date, .time, .location, .actor]) { item in
                if item == .actor && actorOptions.count < 2 {
                    comparisonRow(item)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(occurrence.actorLabel)
                        .accessibilityValue(comparisonAccessibilityValue(item))
                        .accessibilityIdentifier("handoff-field-actor")
                } else if item == .actor {
                    CaregiverPickerMenu(title: occurrence.actorLabel, selection: $proposed.actorID, options: actorOptions) {
                        comparisonRow(item)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Proposed " + occurrence.actorLabel.lowercased())
                    .accessibilityValue(comparisonAccessibilityValue(item))
                    .accessibilityIdentifier("handoff-field-actor")
                } else {
                    Button { field = item } label: { comparisonRow(item) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Change " + occurrence.actionName + " " + item.rawValue)
                        .accessibilityValue(comparisonAccessibilityValue(item))
                        .accessibilityIdentifier("handoff-field-" + item.rawValue)
                }
                if item != .actor { Divider() }
            }
        }
        .padding(.horizontal, 14)
        .background(ModalSheetColors.card, in: .rect(cornerRadius: 14))
    }

    private var actorOptions: [CaregiverPickerOption<String>] {
        store.members.filter { $0.familyID == store.familyID && $0.id != occurrence.counterpartID }
            .sorted { ($0.id != occurrence.current.actorID ? 1 : 0, $0.displayName) < ($1.id != occurrence.current.actorID ? 1 : 0, $1.displayName) }
            .map { CaregiverPickerOption(value: $0.id, name: store.caregiverDisplayName(for: $0.id) ?? $0.displayName, personID: $0.id) }
    }

    private func comparisonAccessibilityValue(_ item: HandoffField) -> String {
        "Current " + fieldValue(item, occurrence.current) + ". Proposed " + fieldValue(item, proposed) + "."
    }

    private func comparisonRow(_ item: HandoffField) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.label(for: occurrence)).font(.caption).foregroundStyle(Color.secondary)
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Current " + occurrence.actionName).font(.subheadline).foregroundStyle(.secondary)
                    valueLabel(item, values: occurrence.current, isProposed: false)
                    Text("Proposed " + occurrence.actionName).font(.subheadline).foregroundStyle(.secondary)
                    valueLabel(item, values: proposed, isProposed: true)
                }
            } else {
                HStack(alignment: .top, spacing: 12) {
                    valueLabel(item, values: occurrence.current, isProposed: false)
                    valueLabel(item, values: proposed, isProposed: true)
                }
            }
        }
        .multilineTextAlignment(.leading).padding(.vertical, 8).contentShape(.rect)
    }

    private func valueLabel(_ item: HandoffField, values: HandoffValues, isProposed: Bool) -> some View {
        HStack(spacing: 4) {
            if item == .actor {
                CaregiverAvatarRow(personID: values.actorID, name: fieldValue(item, values)) {
                    Text(fieldValue(item, values))
                }
            } else { Text(fieldValue(item, values)) }
            Spacer(minLength: 0)
            if isProposed && (item != .actor || actorOptions.count > 1) { SwapChevron() }
        }
        .foregroundStyle(isProposed && (item != .actor || actorOptions.count > 1) ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.primary))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func fieldValue(_ item: HandoffField, _ value: HandoffValues) -> String {
        switch item {
        case .date: day.handoffDate(value.date)
        case .time: day.handoffTime(value)
        case .location: value.location.isEmpty ? "Not set" : value.location
        case .actor: occurrence.caregiverName(value.actorID, store: store)
        case .children: store.handoffChildren(childIDs)
        }
    }

    private struct OvernightWarning {
        let changes: [HandoffOvernightChange]
        let nights: String
        let ranges: [String]
        let consequence: String

        var card: some View {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.headline).foregroundStyle(ModalSheetColors.warningAmber).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(nights) would change").font(.headline).foregroundStyle(.primary)
                    if !ranges.isEmpty { Text(ranges.joined(separator: ", ")) }
                    Text(consequence)
                }
                .font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(ModalSheetColors.card.opacity(0.7), in: .rect(cornerRadius: 14))
            .accessibilityElement(children: .combine).accessibilityIdentifier("handoff-overnight-warning")
        }
    }

    private func overnightWarning(for evaluation: Assessment) -> OvernightWarning? {
        guard connectionProblem == nil, case .valid(let changes) = evaluation, !changes.isEmpty else { return nil }
        let dates = Set(changes.map(\.date)).sorted().compactMap(day.date)
        let groups = HandoffOvernightChange.grouped(changes, day: day)
        guard let firstDate = dates.first, let firstGroup = groups.first else { return nil }
        let subject = store.handoffChildren(Array(Set(changes.map(\.childID))))
        let sameOutcome = groups.allSatisfy { group in
            group.childIDs == firstGroup.childIDs && group.current == firstGroup.current && group.proposed == firstGroup.proposed
        }
        let consequence: String
        if sameOutcome {
            let current = occurrence.caregiverName(firstGroup.current, store: store)
            let proposed = occurrence.caregiverName(firstGroup.proposed, store: store)
            consequence = String(localized: "\(subject) would stay with \(proposed) instead of \(current).")
        } else {
            consequence = String(localized: "Affected children · \(subject)")
        }
        if dates.count == 1 {
            let weekday = day.format(firstDate, style: .dateTime.weekday(.wide).locale(locale))
            return .init(changes: changes, nights: String(localized: "\(weekday) night"), ranges: [], consequence: consequence)
        }
        let includeYear = dates.last.map { !day.calendar.isDate(firstDate, equalTo: $0, toGranularity: .year) } ?? false
        let ranges = SwapReviewDateLayout.runs(from: dates, day: day).map {
            day.swapDateRange(from: $0.id, through: $0.end, includingYear: includeYear, locale: locale)
        }
        return .init(changes: changes, nights: String(localized: "\(dates.count) nights"), ranges: ranges, consequence: consequence)
    }

    @ViewBuilder private func ordinaryFeedback(_ evaluation: Assessment) -> some View {
        switch evaluation {
        case .blocked(let reason): Text(reason).font(.subheadline)
        case .valid(let changes):
            if changes.isEmpty, let night = day.date(occurrence.current.date), !childIDs.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "moon.fill").font(.caption).accessibilityHidden(true)
                    Text(store.handoffOvernightSummary(childIDs, date: night, day: day, timeline: timeline))
                }
                .font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private func requestForDraft(_ changes: [HandoffOvernightChange]) throws -> FamilyRecord {
        var snapshot = request
        var fields = try occurrence.proposalFields(proposed: proposed, children: childIDs, overnightChanges: changes)
        fields["status"] = "pending"
        fields["proposer"] = store.accountID
        fields["recipient"] = store.coParentID
        fields["baseRevision"] = counter?.payload["baseRevision"] ?? String(store.approvedRevision)
        fields["note"] = counter?.payload["note"]
        let names = store.children.filter { childIDs.contains($0.id) }.map { ($0.id, store.handoffChildName($0)) }
        fields["childNames"] = String(decoding: try JSONEncoder().encode(Dictionary(uniqueKeysWithValues: names)), as: UTF8.self)
        snapshot.payload = fields
        try ScheduleRequestScope.recordCaregiverNames(in: &snapshot, store: store)
        return snapshot
    }

    private func openReview(_ changes: [HandoffOvernightChange]) {
        do {
            reviewedRequest = try requestForDraft(changes)
            sendError = nil
            reviewing = true
        } catch { sendError = error.localizedDescription }
    }

    private func reviewedIssue(_ record: FamilyRecord, evaluation: Assessment) -> String? {
        if let connectionProblem { return connectionProblem }
        if case .blocked(let message) = evaluation { return message }
        guard record.payload["baseRevision"].flatMap(Int.init) == store.approvedRevision else {
            return "The approved schedule has changed. Go back to review the handoff and nights again."
        }
        if case .valid(let current) = evaluation, Set(current) != Set(HandoffOvernightChange.stored(in: record) ?? []) {
            return "The overnight changes differ from the plan you reviewed. Go back to review the affected nights."
        }
        return nil
    }

    private func combinedReview(_ terms: HandoffOvernightTerms, evaluation: Assessment) -> some View {
        let problem = reviewedIssue(terms.record, evaluation: evaluation)
        let recipient = store.custodyName(terms.record.payload["recipient"] ?? "")
        let message = Text(sendError ?? problem ?? "Both changes take effect when " + recipient + " accepts.")
            .font(.subheadline).multilineTextAlignment(.center).frame(maxWidth: .infinity)
        return VStack(spacing: 0) {
            ScrollView {
                HandoffOvernightReviewContent(terms: terms)
                if typeSize.isAccessibilitySize { message.padding(.horizontal, 20).padding(.bottom, 12) }
            }
            SwapRequestFooter { if !typeSize.isAccessibilitySize { message } } action: {
                Button(sendError == nil ? "Send request to " + recipient : "Retry sending request") {
                    Task { await save(terms.record) }
                }
                .buttonStyle(PrimaryAction()).disabled(saving || problem != nil).accessibilityIdentifier("combined-handoff-send")
            }
        }
        .interactiveDismissDisabled(saving)
        .swapNavigation(title: "Review change", backTitle: occurrence.direction == .pickup ? "Pickup" : "Drop-off", sending: saving,
                        backAction: { reviewing = false }, close: close)
    }

    private func sendPickupOnly() async {
        guard !saving, proposed != occurrence.current, !childIDs.isEmpty, connectionProblem == nil,
              case .valid(let changes) = assessment, changes.isEmpty else { return }
        do { try await save(requestForDraft(changes)) }
        catch { sendError = error.localizedDescription }
    }

    private func save(_ snapshot: FamilyRecord) async {
        guard !saving else { return }
        if let problem = reviewedIssue(snapshot, evaluation: assessment) { sendError = problem; return }
        saving = true
        defer { saving = false }
        do {
            try timeline.validateHandoffRequest(snapshot)
            try await store.save(snapshot)
            onSent(snapshot)
        } catch { sendError = error.localizedDescription }
    }
}
