import SwiftUI

struct OvernightDraft: Equatable {
    var initialized = false
    var childIDs = [String]()
    var dates = Set<String>()
    var caregiverID: String?
    var month = Date.now
    var proposalID = UUID().uuidString.lowercased()

    @MainActor static func start(children: [String], origin: String, counter: FamilyRecord?, store: AppStore) -> Self {
        let day = FamilyDay(zone: store.familyZone)
        var draft = Self(initialized: true, childIDs: children, month: day.date(origin) ?? DevelopmentFixture.calendarNow)
        if let counter, let previous = OvernightPlan(stored: counter) {
            draft.proposalID = counter.id
            draft.childIDs = previous.childIDs
            draft.caregiverID = previous.caregiverID
            draft.dates = Set(previous.dates)
            return draft
        }
        let timeline = CustodyTimeline(records: store.records, zone: store.familyZone)
        let owners = Set(children.map { timeline.agreedOwner(on: origin, child: $0) })
        if owners.count == 1, let owner = owners.first ?? nil,
           let other = CalendarMonthParent.family(in: store).first(where: { $0.id != owner }),
           store.coParentID != nil {
            draft.caregiverID = other.id
            if (try? timeline.overnightPlan(childIDs: children, nights: [origin], caregiverID: other.id)) != nil {
                draft.dates = [origin]
            }
        }
        return draft
    }
}

private enum OvernightField: String, Identifiable { case children, dates, caregiver
    var id: Self { self }
}

struct OvernightComposer: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale
    @ScaledMetric(relativeTo: .footnote) private var arrowClearance: CGFloat = 30
    @Binding var draft: OvernightDraft
    let origin: String
    let counter: FamilyRecord?
    let backTitle: LocalizedStringKey
    let swap: () -> Void
    let pickup: () -> Void
    let close: () -> Void
    let layout: ((SwapSheetLayout) -> Void)?
    let onSent: (FamilyRecord) -> Void

    @State private var field: OvernightField?
    @State private var review: FamilyRecord?
    @State private var reviewing = false
    @State private var saving = false
    @State private var errorText: String?
    @State private var contentHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0

    private var day: FamilyDay { FamilyDay(zone: store.familyZone) }
    private var schedule: SwapSchedule {
        let children = store.children.filter { draft.childIDs.contains($0.id) }
        return SwapSchedule(day: day, familyDay: day, children: children,
            childNames: Dictionary(uniqueKeysWithValues: children.map { ($0.id, store.handoffChildName($0)) }),
            parents: CalendarMonthParent.family(in: store),
            timeline: CustodyTimeline(records: store.records, zone: store.familyZone), cycles: [:],
            pendingRequests: store.records.filter { $0.kind == "proposal" && $0.payload["status"] == "pending" && $0.id != draft.proposalID },
            includesRemovedChild: Set(children.map(\.id)) != Set(draft.childIDs))
    }

    private var recipient: String { store.coParentID.map(store.custodyName) ?? "co-parent" }
    private var permissionIssue: String? {
        guard store.signedIn, store.role == "parent", store.coParentID != nil else { return "Connect a co-parent to request an overnight change." }
        return nil
    }

    private func choice(_ date: Date, staged: Set<String> = [], schedule: SwapSchedule) -> SwapSchedule.Choice {
        let key = day.key(date)
        let side: SwapSide = draft.caregiverID == store.accountID ? .returnNights : .cover
        let night = schedule.night(on: date, for: side)
        func result(_ reason: String?, _ reservation: FamilyRecord? = nil) -> SwapSchedule.Choice {
            .init(night: .init(groups: night.groups, conflict: reason), reservation: reservation)
        }
        if let problem = permissionIssue ?? schedule.childSelectionProblem { return result(problem) }
        guard let caregiver = draft.caregiverID else { return result("Choose a proposed caregiver.") }
        func validate(_ dates: Set<String>) throws {
            _ = try schedule.timeline.overnightPlan(childIDs: draft.childIDs, nights: dates, caregiverID: caregiver, excluding: draft.proposalID)
        }
        do {
            let others = staged.subtracting([key])
            do { try validate(staged.union([key])) }
            catch {
                // A stale selection remains editable. Its conflict belongs to that date.
                guard !others.isEmpty, (try? validate(others)) == nil else { throw error }
                try validate([key])
            }
            return result(nil)
        } catch OvernightPlanIssue.reservation(_, let record) {
            return result(nil, record)
        } catch OvernightPlanIssue.alreadyStays(let child, _, let owner) {
            let ids = night.groups.first(where: { $0.parent?.id == owner })?.childIDs ?? [child]
            let subject = store.handoffChildren(Array(ids))
            let reason = subject + (ids.count == 1 ? " already stays with " : " already stay with ") + store.custodyName(owner) + " that night."
            return result(night.isSplit ? night.caregivers + ". " + reason : reason)
        } catch OvernightPlanIssue.unassigned(let child, _) {
            let name = schedule.childNames[child] ?? "the selected child"
            if !store.online && !schedule.timeline.hasAgreedSchedule(for: child) {
                return result("The agreed schedule for " + name + " is unavailable. Reconnect to refresh it.")
            }
            return result(schedule.timeline.hasAgreedSchedule(for: child) ? "No overnight is scheduled for " + name + "." : "An agreed schedule is needed for " + name + ".")
        } catch { return result(error.localizedDescription) }
    }

    private func evaluated(_ schedule: SwapSchedule) -> (plan: OvernightPlan?, issues: [String]) {
        if let issue = permissionIssue ?? schedule.childSelectionProblem { return (nil, [issue]) }
        guard let caregiver = draft.caregiverID else {
            let groups = day.date(origin).map { schedule.night(on: $0, for: .returnNights) }
            if let groups, groups.groups.contains(where: { $0.parent == nil }) {
                let names = groups.groups.filter { $0.parent == nil }.flatMap(\.children).formatted(.list(type: .and))
                let message = store.online ? "An agreed overnight is needed for " + names + "." : "Reconnect to refresh the agreed overnight for " + names + "."
                return (nil, [day.handoffDate(origin) + " · " + message + " Choose children or another night."])
            }
            return (nil, ["Choose a proposed caregiver and nights that can change for the selected children."])
        }
        guard !draft.dates.isEmpty else {
            let problem = day.date(origin).flatMap { choice($0, schedule: schedule).reason }
            return (nil, problem.map { [day.handoffDate(origin) + " · " + $0] } ?? [])
        }
        do {
            return (try schedule.timeline.overnightPlan(childIDs: draft.childIDs, nights: draft.dates,
                        caregiverID: caregiver, excluding: draft.proposalID), [])
        } catch {
            let issues = draft.dates.sorted().compactMap { key in
                day.date(key).flatMap { choice($0, schedule: schedule).reason }.map { day.handoffDate(key) + " · " + $0 }
            }
            return (nil, issues.isEmpty ? [error.localizedDescription] : issues)
        }
    }

    var body: some View {
        let schedule = schedule
        let result = evaluated(schedule)
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if counter == nil {
                        SwapRequestTypePicker(canChooseOvernight: true, selectedIndex: 1, swap: swap, overnight: {}, pickup: pickup)
                    }
                    VStack(spacing: 0) {
                        row("Children", value: store.handoffChildren(draft.childIDs), id: "overnight-children") { field = .children }
                        Divider().padding(.horizontal, 15)
                        row(draft.dates.count == 1 ? "Night" : "Nights", value: nightValue, id: "overnight-nights") {
                            field = .dates
                        }
                    }.background(ModalSheetColors.card, in: .rect(cornerRadius: 14))
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Overnight stay").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
                        stayComparison(schedule)
                    }
                    if let plan = result.plan, let summary = plan.handoffPreview(in: store) {
                        Label(summary, systemImage: "arrow.left.arrow.right").font(.subheadline).foregroundStyle(.secondary)
                            .accessibilityIdentifier("overnight-handoff-preview")
                    }
                    ForEach(result.issues, id: \.self) { Text($0).font(.subheadline) }
                    if !store.online, draft.childIDs.contains(where: { !schedule.timeline.hasAgreedSchedule(for: $0) }) {
                        Button("Refresh schedule") { Task { await store.refresh() } }.frame(minHeight: 44)
                    }
                    if let errorText { Text(errorText).font(.subheadline) }
                    Text("The schedule changes when \(recipient) accepts.").font(.subheadline).foregroundStyle(.secondary)
                }.fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onCalendarSheetHeightChange { contentHeight = $0 }
            }.scrollBounceBehavior(.basedOnSize)
            Button(reviewLabel) {
                do {
                    guard let plan = evaluated(self.schedule).plan else { return }
                    review = try proposal(for: plan)
                    errorText = nil
                    reviewing = true
                } catch { errorText = error.localizedDescription }
            }.buttonStyle(PrimaryAction()).disabled(result.plan == nil)
                .accessibilityIdentifier("overnight-review").padding(.horizontal, 18).padding(.vertical, 12)
                .onCalendarSheetHeightChange { footerHeight = $0 }.confirmationActionBar()
        }
        .swapNavigation(title: "Adjust schedule", backTitle: backTitle, root: true, showsControls: !reviewing, close: close)
        .sheet(item: $field) { field in fieldEditor(field) }
        .navigationDestination(isPresented: $reviewing) {
            if let record = review, let plan = OvernightPlan(stored: record) { reviewScreen(record, plan: plan) }
        }
        .onChange(of: reviewing) { _, _ in updateHeight() }
        .onChange(of: contentHeight + footerHeight) { _, _ in updateHeight() }
        .onChange(of: draft) { _, _ in errorText = nil }
    }

    private func updateHeight() {
        layout?(reviewing ? .expanded : .composer(contentHeight: contentHeight > 0 && footerHeight > 0 ? contentHeight + footerHeight : nil, handoff: true))
    }

    private var reviewLabel: String {
        draft.dates.isEmpty ? "Review nights" : "Review \(draft.dates.count) " + (draft.dates.count == 1 ? "night" : "nights")
    }
    private var nightValue: String {
        if draft.dates.isEmpty { return "Select nights" }
        if draft.dates.count == 1, let key = draft.dates.first { return day.handoffDate(key) }
        return day.swapDateSummary(for: draft.dates.sorted(), relativeTo: day.date(origin), locale: locale)
    }

    private func row(_ title: String, value: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout())) {
                    Text(title).font(.headline)
                    if !typeSize.isAccessibilitySize { Spacer(minLength: 6) }
                    Text(value)
                }
                if typeSize.isAccessibilitySize { Spacer() }
                SwapChevron()
            }.padding(.horizontal, 15).padding(.vertical, 10).frame(minHeight: 46).contentShape(.rect)
        }.buttonStyle(.plain).accessibilityLabel(title).accessibilityValue(value).accessibilityIdentifier(id)
    }

    private func stayComparison(_ schedule: SwapSchedule) -> some View {
        let keys = draft.dates.isEmpty ? [origin] : draft.dates.sorted()
        var childrenByOwner: [String?: Set<String>] = [:]
        for key in keys {
            for child in draft.childIDs {
                let id = schedule.timeline.agreedOwner(on: key, child: child)
                childrenByOwner[id, default: []].insert(child)
            }
        }
        let owners = Set(childrenByOwner.keys)
        let currentParents = schedule.parents.filter { owners.contains($0.id) }
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(alignment: .overnightAvatarCenter, spacing: arrowClearance))
        return layout {
            VStack(alignment: .leading, spacing: 6) {
                Text("Currently with").font(.subheadline).foregroundStyle(.secondary)
                if owners.count == 1, let id = owners.first ?? nil {
                    caregiver(id).overnightArrowEndpoint(.trailing)
                } else if owners.count > 1 {
                    ForEach(currentParents, id: \.caregiverID) { parent in
                        caregiver(parent.id).overnightArrowEndpoint(.trailing, active: parent.id == currentParents.first?.id)
                        Text(store.handoffChildren(Array(childrenByOwner[parent.id] ?? []))).font(.caption).foregroundStyle(.secondary)
                    }
                    if let unscheduled = childrenByOwner[nil] {
                        Text("No overnight scheduled for " + store.handoffChildren(Array(unscheduled), summarizeFamily: false)).font(.subheadline)
                            .overnightArrowEndpoint(.trailing, active: currentParents.isEmpty)
                    }
                } else { Text("Unscheduled").overnightArrowEndpoint(.trailing) }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Button { field = .caregiver } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Proposed stay").font(.subheadline).foregroundStyle(.secondary)
                    HStack(spacing: 4) {
                        if let id = draft.caregiverID {
                            caregiver(id).overnightArrowEndpoint(.leading)
                        } else {
                            Text("Choose parent").overnightArrowEndpoint(.leading)
                        }
                        SwapChevron()
                    }.foregroundStyle(.tint)
                }.frame(maxWidth: .infinity, alignment: .leading).frame(minHeight: 44).contentShape(.rect)
            }.buttonStyle(.plain).accessibilityIdentifier("overnight-caregiver")
        }
        .overlayPreferenceValue(OvernightArrowEndpoints.self) { endpoints in
            if !typeSize.isAccessibilitySize, let name = endpoints[.trailing], let avatar = endpoints[.leading] {
                GeometryReader { geometry in
                    let from = geometry[name]
                    let to = geometry[avatar]
                    Image(systemName: "arrow.forward")
                        .font(.footnote).foregroundStyle(.secondary)
                        .position(x: (from.x + to.x) / 2, y: to.y)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .padding(15).background(ModalSheetColors.card, in: .rect(cornerRadius: 14))
    }

    private func caregiver(_ id: String) -> some View {
        let name = store.custodyName(id)
        return CaregiverAvatarRow(personID: id, name: name, size: .compact) { Text(name).font(.headline) }
    }

    @ViewBuilder private func fieldEditor(_ field: OvernightField) -> some View {
        switch field {
        case .children:
            CalendarEventChildrenPicker(children: store.children, selected: draft.childIDs, showsCancel: true) { ids in
                draft.childIDs = ids
                if draft.caregiverID == nil {
                    draft.caregiverID = OvernightDraft.start(children: ids, origin: origin, counter: nil, store: store).caregiverID
                }
            }
        case .caregiver:
            OvernightCaregiverPicker(parents: CalendarMonthParent.family(in: store), selected: draft.caregiverID) { draft.caregiverID = $0 }
        case .dates:
            let schedule = schedule
            OvernightNightPicker(schedule: schedule, proposedCaregiverID: draft.caregiverID,
                childSummary: store.handoffChildren(draft.childIDs), dates: draft.dates, month: $draft.month,
                choice: { date, staged in choice(date, staged: staged, schedule: schedule) }, apply: { draft.dates = $0 })
        }
    }

    private func proposal(for plan: OvernightPlan) throws -> FamilyRecord {
        guard let recipient = store.coParentID else { throw WeekError("Connect a co-parent to send this request.") }
        var record = counter ?? FamilyRecord(kind: "proposal", payload: [:])
        record.id = draft.proposalID
        record.payload = try plan.fields()
        record.payload["status"] = "pending"
        record.payload["proposer"] = store.accountID
        record.payload["recipient"] = recipient
        record.payload["baseRevision"] = String(store.approvedRevision)
        record.payload["note"] = counter?.payload["note"] ?? ""
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        record.payload["childNames"] = String(decoding: try encoder.encode(schedule.childNames), as: UTF8.self)
        try ScheduleRequestScope.recordCaregiverNames(in: &record, store: store)
        do { try HandoffOvernightChange.validateSize(of: record.payload) }
        catch { throw WeekError("This proposal is too large for one request. Choose fewer nights.") }
        return record
    }

    private func reviewScreen(_ record: FamilyRecord, plan: OvernightPlan) -> some View {
        let reason = reviewIssue(record)
        return VStack(spacing: 0) {
            ScrollView {
                OvernightReviewContent(plan: plan, record: record)
                if let message = errorText ?? reason { Text(message).font(.subheadline).padding(.horizontal, 18) }
            }
            SwapRequestFooter {
                Text("The schedule changes when \(recipient) accepts.").font(.subheadline).multilineTextAlignment(.center)
            } action: {
                Button("Send request to \(recipient)") {
                    Task { await send(record) }
                }.buttonStyle(PrimaryAction()).disabled(saving || reason != nil).accessibilityIdentifier("overnight-send")
            }
        }.swapNavigation(title: "Review change", backTitle: "Nights", sending: saving,
            backAction: { reviewing = false; errorText = nil }, close: close)
            .interactiveDismissDisabled(saving)
    }

    private func reviewIssue(_ record: FamilyRecord) -> String? {
        if let permissionIssue { return permissionIssue }
        if !store.online { return "Reconnect to send this request." }
        do { try schedule.timeline.validateOvernightRequest(record, children: store.children); return nil }
        catch { return error.localizedDescription }
    }

    @MainActor private func send(_ record: FamilyRecord) async {
        guard !saving else { return }
        if let issue = reviewIssue(record) { errorText = issue; return }
        saving = true
        defer { saving = false }
        do {
            try await store.save(record)
            onSent(record)
        } catch { errorText = error.localizedDescription }
    }
}

private struct OvernightArrowEndpoints: PreferenceKey {
    static let defaultValue: [HorizontalEdge: Anchor<CGPoint>] = [:]
    static func reduce(value: inout [HorizontalEdge: Anchor<CGPoint>], nextValue: () -> [HorizontalEdge: Anchor<CGPoint>]) {
        value.merge(nextValue()) { first, _ in first }
    }
}

private extension VerticalAlignment {
    enum OvernightAvatarCenter: AlignmentID {
        static func defaultValue(in dimensions: ViewDimensions) -> CGFloat { dimensions[VerticalAlignment.center] }
    }
    static let overnightAvatarCenter = VerticalAlignment(OvernightAvatarCenter.self)
}

private extension View {
    // CaregiverAvatarRow hugs the avatar at its leading edge and the name at its trailing edge.
    @ViewBuilder func overnightArrowEndpoint(_ edge: HorizontalEdge, active: Bool = true) -> some View {
        if active {
            anchorPreference(key: OvernightArrowEndpoints.self, value: edge == .leading ? .leading : .trailing) { [edge: $0] }
                .alignmentGuide(.overnightAvatarCenter) { $0[VerticalAlignment.center] }
        } else {
            self
        }
    }
}

private struct OvernightCaregiverPicker: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let parents: [CalendarMonthParent]
    @State private var staged: String?
    let apply: (String) -> Void

    init(parents: [CalendarMonthParent], selected: String?, apply: @escaping (String) -> Void) {
        self.parents = parents
        _staged = State(initialValue: selected)
        self.apply = apply
    }

    var body: some View {
        NavigationStack {
            List(parents, id: \.caregiverID) { parent in
                Button { staged = parent.id } label: {
                    HStack {
                        CaregiverAvatarRow(personID: parent.id, name: parent.name) {
                            Text(parent.pickerName(in: parents, store: store)).foregroundStyle(.primary)
                        }
                        Spacer()
                        if staged == parent.id { Image(systemName: "checkmark").accessibilityHidden(true) }
                    }.contentShape(.rect)
                }.buttonStyle(.plain).accessibilityAddTraits(staged == parent.id ? .isSelected : []).listRowBackground(ModalSheetColors.card)
            }.scrollContentBackground(.hidden).modalSheetPage()
                .navigationTitle("Proposed stay").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { if let staged { apply(staged); dismiss() } }.disabled(staged == nil) }
                }
        }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible).modalSheetSurface()
    }
}
