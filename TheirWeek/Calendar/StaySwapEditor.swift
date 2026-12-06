import SwiftUI

enum SwapSheetLayout {
    case composer(contentHeight: CGFloat?, handoff: Bool = false)
    case expanded
}

struct HandoffComposerSession {
    var selected = false
    var overnightSelected = false
    var overnightDraft: OvernightDraft?
    var drafts: [String: HandoffEditorDraft] = [:]
}

struct StaySwapEditor: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var selectedIDs: [String]
    @State private var nights = SwapNights(taking: [], giving: [])
    @State private var proposal: FamilyRecord
    @State private var deviceSchedules = [String: ScheduleDraft]()
    @State private var route: SwapRoute?
    @State private var handoffTab = false
    @State private var editingHandoff: ScheduledHandoff?
    @State private var choseHandoffFromList = false
    @State private var regrouped: (occurrence: ScheduledHandoff, children: [String], reason: String)?
    @State private var overnightTab = false
    @State private var overnightDraft = OvernightDraft()
    @State private var sending = false
    @State private var initialized = false
    @State private var errorText: String?
    @State private var bodyHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0
    @Binding private var handoffSession: HandoffComposerSession

    let handoffStay: FamilyCustodyStay?
    let fromStay: Bool
    let handoffChildIDs: [String]
    let onHandoffSent: ((FamilyRecord) -> Void)?
    let selectedNight: Date
    let zone: TimeZone?
    let counter: FamilyRecord?
    let editing: FamilyRecord?
    let close: (() -> Void)?
    let backTitle: LocalizedStringKey
    @State private var submittedID: String?
    let openReceipt: ((String) -> Void)?
    let onSwapSent: (String) -> Void
    let layout: ((SwapSheetLayout) -> Void)?

    init(childIDs: [String], selectedNight: Date, zone: TimeZone? = nil, counter: FamilyRecord? = nil,
         editing: FamilyRecord? = nil,
         handoffStay: FamilyCustodyStay? = nil, fromStay: Bool = false,
         handoffSession: Binding<HandoffComposerSession> = .constant(HandoffComposerSession()),
         onHandoffSent: ((FamilyRecord) -> Void)? = nil,
         backTitle: LocalizedStringKey = "Request", close: (() -> Void)? = nil,
         openReceipt: ((String) -> Void)? = nil, onSwapSent: @escaping (String) -> Void,
         layout: ((SwapSheetLayout) -> Void)? = nil) {
        _selectedIDs = State(initialValue: childIDs)
        if let editing, let saved = Self.savedNights(for: editing) {
            _nights = State(initialValue: saved)
        }
        _proposal = State(initialValue: editing ?? counter ?? FamilyRecord(kind: "proposal", payload: [:]))
        self.handoffStay = handoffStay
        self.fromStay = fromStay
        self.handoffChildIDs = childIDs
        _handoffSession = handoffSession
        self.onHandoffSent = onHandoffSent
        self.selectedNight = selectedNight
        self.zone = zone
        self.counter = counter
        self.editing = editing
        self.close = close
        self.backTitle = backTitle
        self.openReceipt = openReceipt
        self.onSwapSent = onSwapSent
        self.layout = layout
    }

    private var day: FamilyDay { FamilyDay(zone: zone ?? store.familyZone) }
    private var children: [FamilyRecord] { store.children.filter { selectedIDs.contains($0.id) } }
    private var selectedNames: String { children.map(childName).joined(separator: ", ") }
    private var childSummary: String {
        if children.isEmpty { return "Select children" }
        if children.count == store.children.count { return "All children" }
        return selectedNames
    }

    private func childName(_ child: FamilyRecord) -> String {
        child.childPickerName(in: store.children)
    }

    private var schedule: SwapSchedule {
        let cycles = children.reduce(into: [String: CustodyCycle]()) { result, child in
            // Display a saved rotation on dates before the first effective shared agreement.
            // Swap eligibility still requires an approved overnight for every selected child.
            if let draft = deviceSchedules[child.id] ?? deviceSchedules[""] {
                result[child.id] = draft.cycle(parent: store.accountID, coParent: store.coParentID ?? "co-parent")
            }
        }
        return SwapSchedule(day: day, familyDay: FamilyDay(zone: store.familyZone), children: children,
                            childNames: Dictionary(uniqueKeysWithValues: children.map { ($0.id, childName($0)) }),
                            parents: editing.map { ScheduleRequestScope.participants(for: $0, store: store) }
                                ?? CalendarMonthParent.family(in: store),
                            timeline: CustodyTimeline(records: store.records, zone: store.familyZone), cycles: cycles,
                            pendingRequests: store.records.filter {
                                $0.kind == "proposal" && $0.payload["status"] == "pending" && $0.id != proposal.id &&
                                ($0.payload["type"] != "handoff" || !Set(selectedIDs).isDisjoint(with: ScheduleRequestScope.childIDs(in: $0)))
                            }, includesRemovedChild: children.count != Set(selectedIDs).count)
    }

    var body: some View {
        Group {
            if let submittedID {
                NavigationStack {
                    PendingScheduleRequestDetail(proposalID: submittedID, backTitle: nil, back: closeFlow, close: closeFlow)
                }
                .fittingPendingSwapSheet()
                .presentationDragIndicator(.visible)
                .modalSheetSurface()
            } else if close != nil {
                adjustment
            } else {
                NavigationStack { adjustment }
                    .fittingPendingSwapSheet()
                    .presentationDragIndicator(.visible)
                    .modalSheetSurface()
            }
        }
        .interactiveDismissDisabled(sending || editing != nil)
        .onAppear {
            guard !initialized else { return }
            if let counter, let saved = SwapNights(payload: counter.payload, takingParent: store.accountID) { nights = saved }
            deviceSchedules = (try? store.appliedCalendarSchedules()) ?? [:]
            initialized = true
            if handoffSession.overnightSelected || counter.flatMap(OvernightPlan.init(stored:)) != nil { openOvernight() }
            else if handoffSession.selected { openHandoffs() }
        }
    }

    private func stayBoundaries(in timeline: CustodyTimeline) -> [ScheduledHandoff] {
        guard let stay = handoffStay else { return [] }
        let first = stay.days.key(stay.stay.start)
        let departure = stay.stay.end.map { stay.days.key(stay.days.adding(1, to: $0)) }
        let scopedChildren = Set(stay.children.map(\.id)).intersection(handoffChildIDs)
        return timeline.handoffs(for: stay, childIDs: store.children.map(\.id)).filter { item in
            guard !item.isIndependent, !scopedChildren.isDisjoint(with: item.childIDs) else { return false }
            return ([item.anchor, item.current.date].contains(first) && item.recipientID == stay.stay.parentID)
                || (departure.map { [item.anchor, item.current.date].contains($0) } == true && item.sourceID == stay.stay.parentID)
        }
    }

    private func applicableHandoffs(in timeline: CustodyTimeline) -> [ScheduledHandoff] {
        if let regrouped {
            let dates = Set(regrouped.children.flatMap { child in
                timeline.handoffs(anchoredOn: regrouped.occurrence.anchor, child: child).map(\.current.date)
            }).union([regrouped.occurrence.current.date])
            return dates.sorted().flatMap { timeline.handoffs(on: $0, childIDs: store.children.map(\.id)) }
                .filter { !Set(regrouped.children).isDisjoint(with: $0.childIDs) }
        }
        if fromStay { return stayBoundaries(in: timeline) }
        let familyIDs = store.children.map(\.id)
        let relevant = Set(handoffChildIDs)
        return timeline.handoffs(on: day.key(selectedNight), childIDs: familyIDs)
            .filter { !relevant.isDisjoint(with: $0.childIDs) }
    }

    private func openOvernight() {
        if let retained = handoffSession.overnightDraft { overnightDraft = retained }
        if !overnightDraft.initialized {
            overnightDraft = OvernightDraft.start(children: handoffChildIDs, origin: day.key(selectedNight), counter: counter, store: store)
        }
        handoffSession.overnightDraft = overnightDraft
        handoffSession.selected = false
        handoffSession.overnightSelected = true
        handoffTab = false
        overnightTab = true
    }

    private func openHandoffs() {
        overnightTab = false
        handoffSession.overnightSelected = false
        regrouped = nil
        let occurrences = applicableHandoffs(in: CustodyTimeline(records: store.records, zone: store.familyZone))
        choseHandoffFromList = false
        editingHandoff = occurrences.count == 1 ? occurrences[0] : nil
        handoffTab = true
        handoffSession.selected = true
    }

    @ViewBuilder private var adjustment: some View {
        if let editing, let saved = Self.savedNights(for: editing) {
            PendingSwapEditFlow(original: editing, savedNights: saved, schedule: schedule,
                                childIDs: $selectedIDs, nights: $nights,
                                connectionProblem: connectionProblem, saving: sending, saveError: errorText,
                                close: closeFlow, save: { Task { await send() } })
                .onChange(of: nights) { errorText = nil }
                .onChange(of: selectedIDs) { errorText = nil }
        } else if editing != nil {
            ContentUnavailableView("These nights could not be loaded", systemImage: "calendar",
                                   description: Text("Return to the request to review its saved dates."))
                .navigationTitle("Edit swap request").navigationBarTitleDisplayMode(.inline)
        } else if overnightTab {
            OvernightComposer(draft: $overnightDraft, origin: day.key(selectedNight), counter: counter,
                backTitle: backTitle, swap: {
                    overnightTab = false
                    handoffSession.overnightSelected = false
                }, pickup: openHandoffs, close: closeFlow, layout: layout, onSent: { record in
                    handoffSession.overnightDraft = nil
                    if let onHandoffSent { onHandoffSent(record) } else { showReceipt(record) }
                })
                .onChange(of: overnightDraft) { _, value in handoffSession.overnightDraft = value }
        } else if handoffTab {
            let timeline = CustodyTimeline(records: store.records, zone: store.familyZone)
            Group {
                if let occurrence = editingHandoff {
                    ScheduledHandoffEditor(occurrence: occurrence, preselected: regrouped?.children ?? handoffChildIDs,
                        related: timeline.handoffs(on: occurrence.current.date, childIDs: store.children.map(\.id)),
                        backTitle: choseHandoffFromList ? "Handoffs" : backTitle,
                        back: {
                            if choseHandoffFromList { editingHandoff = nil } else { dismiss() }
                        }, close: closeFlow,
                        setReviewExpanded: { expanded in
                            layout?(expanded ? .expanded : .composer(contentHeight: nil, handoff: true))
                        }, regroup: { _, ids, reason in
                            regrouped = (occurrence, ids, reason)
                            editingHandoff = nil
                            choseHandoffFromList = true
                        },
                        draft: handoffSession.drafts[occurrence.id],
                        onDraftChange: { handoffSession.drafts[occurrence.id] = $0 },
                        contentHeight: { layout?(.composer(contentHeight: $0, handoff: true)) },
                        onSent: { record in
                            if let onHandoffSent { onHandoffSent(record) } else { showReceipt(record) }
                        })
                } else {
                    handoffChooser(in: timeline)
                }
            }
        } else {
            composer
        }
    }

    private func handoffChooser(in timeline: CustodyTimeline) -> some View {
        let handoffs = applicableHandoffs(in: timeline)
        let ids = regrouped?.children ?? handoffChildIDs
        let scope = Set(ids)
        let viewed = regrouped.flatMap { day.date($0.occurrence.current.date) } ?? selectedNight
        let now = DevelopmentFixture.calendarNow
        let isEmptyDay = !fromStay && handoffs.isEmpty
        let next = isEmptyDay ? timeline.nextHandoffs(after: day.key(viewed),
            childIDs: store.children.map(\.id), including: scope, now: now) : []
        let nextIDs = Set(next.map(\.id))
        let other = isEmptyDay && store.signedIn && store.role == "parent" ? stayBoundaries(in: timeline).filter { item in
            item.isUpcoming(at: now) && !nextIDs.contains(item.id) && item.childIDs.contains { child in
                scope.contains(child) && timeline.issue(for: item, proposed: item.current, children: [child]) == nil
            }
        } : []
        return ScheduledHandoffChooser(handoffs: handoffs, nextHandoffs: next, otherBoundaries: other,
            childIDs: ids, originDate: viewed, day: day, stayContext: fromStay, backTitle: backTitle, reason: regrouped?.reason,
            back: { if regrouped != nil { regrouped = nil } else { dismiss() } }, close: closeFlow,
            choose: { occurrence in
                choseHandoffFromList = true
                editingHandoff = occurrence
            }, swap: {
                handoffSession.selected = false
                handoffTab = false
            },
            overnight: openOvernight,
            contentHeight: { layout?(.composer(contentHeight: $0, handoff: true)) })
    }

    private func showReceipt(_ record: FamilyRecord) {
        if let openReceipt { openReceipt(record.id) }
        else { submittedID = record.id }
    }

    private var composer: some View {
        let schedule = schedule
        let conflict = schedule.firstConflict(in: nights)
        let connection = connectionProblem
        let issue = conflict?.reason ?? schedule.childSelectionProblem
        let hasBothSides = !nights.taking.isEmpty && !nights.giving.isEmpty
        let complete = hasBothSides && schedule.childSelectionProblem == nil && conflict == nil
        let review = hasBothSides && (nights.taking.count > 1 || nights.giving.count > 1)
        let primaryTitle: String
        if review { primaryTitle = "Review swap" }
        else if errorText != nil { primaryTitle = "Retry sending request" }
        else { primaryTitle = sendTitle(schedule) }
        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    SwapRequestTypePicker(canChooseOvernight: counter == nil && !handoffChildIDs.isEmpty, overnight: openOvernight, pickup: openHandoffs)
                    childRow
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Nights to swap")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityAddTraits(.isHeader)
                        VStack(spacing: 0) {
                            sideRow(.cover, schedule: schedule)
                            Divider().padding(.horizontal, 16)
                            sideRow(.returnNights, schedule: schedule)
                        }
                        .background(ModalSheetColors.card, in: .rect(cornerRadius: 14))
                    }
                    if let feedback = issue ?? errorText, feedback != connection {
                        Text(feedback)
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("swap-validation")
                    }
                    Text(connection ?? String(localized: "The schedule changes when \(schedule.otherName) accepts."))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 22)
                .padding(.top, 16)
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onCalendarSheetHeightChange { bodyHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            Button(primaryTitle) {
                if review { route = .review } else { Task { await send() } }
            }
            .buttonStyle(PrimaryAction())
            .disabled(!initialized || !complete || sending || (!review && connection != nil))
            .accessibilityIdentifier("swap-primary")
            .padding(.horizontal, 22)
            .padding(.top, 12)
            .padding(.bottom, 12)
            .onCalendarSheetHeightChange { footerHeight = $0 }
            .confirmationActionBar()
        }
        .disabled(sending)
        .swapNavigation(title: "Adjust schedule", backTitle: backTitle,
                        root: true, sending: sending, showsControls: route == nil, close: closeFlow)
        .navigationDestination(item: $route) { route in
            destination(route, schedule: schedule)
        }
        // The measurements survive a request-type switch. Reapply them when Swap days returns.
        .onChange(of: bodyHeight + footerHeight, initial: true) { _, _ in
            if route == nil { reportLayout() }
        }
        .onChange(of: route) { _, _ in reportLayout() }
        .onChange(of: selectedIDs) { errorText = nil }
        .onChange(of: nights) { errorText = nil }
    }

    private func reportLayout() {
        if submittedID != nil || route != nil {
            layout?(.expanded)
        } else {
            let measured = bodyHeight > 0 && footerHeight > 0 ? bodyHeight + footerHeight : nil
            layout?(.composer(contentHeight: measured))
        }
    }

    private func returnToComposer() {
        // Restore the composer's detent before the navigation pop starts.
        layout?(.composer(contentHeight: nil))
        route = nil
    }

    private var childRow: some View {
        Button { route = .children } label: {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    Text("Children").font(.headline)
                    Spacer(minLength: 6)
                    SwapPickerValue(value: childSummary).fixedSize()
                }
                if children.count > 1 && children.count < store.children.count {
                    HStack(spacing: 8) {
                        Text("Children").font(.headline)
                        Spacer(minLength: 6)
                        SwapPickerValue(value: String(localized: "\(children.count) children")).fixedSize()
                    }
                }
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Children").font(.headline)
                        Text(childSummary).font(.subheadline)
                    }
                    Spacer(minLength: 4)
                    SwapChevron()
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(ModalSheetColors.card, in: .rect(cornerRadius: 14))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Children")
        .accessibilityValue(childSummary)
        .accessibilityHint(childSummary == "All children" ? selectedNames : "")
        .accessibilityIdentifier("swap-children")
    }

    private func sideRow(_ side: SwapSide, schedule: SwapSchedule) -> some View {
        let title = schedule.pickerTitle(for: side)
        let keys = nights[keyPath: side.dates]
        let summary = keys.isEmpty ? String(localized: "No nights selected") :
            day.swapDateSummary(for: keys.sorted(), relativeTo: selectedNight, locale: locale)
        return Button { route = .nights(side, chooseOtherSide: nights[keyPath: side.opposite.dates].isEmpty) } label: {
            SwapSideRow(title: title, summary: summary, proposedParent: schedule.parent(for: side))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(summary)
        .accessibilityHint(keys.isEmpty ? "Choose nights." : "Edit selected nights.")
        .accessibilityIdentifier(side == .cover ? "swap-giving" : "swap-taking")
    }

    @ViewBuilder private func destination(_ route: SwapRoute, schedule: SwapSchedule) -> some View {
        switch route {
        case .children:
            CalendarEventChildrenPicker(children: store.children, selected: selectedIDs, embeddedClose: closeFlow) { selectedIDs = $0 }
        case .nights(let side, let chooseOtherSide):
            SwapNightPicker(schedule: schedule, side: side, step: chooseOtherSide ? .first : .edit,
                            nights: $nights, originatingNight: selectedNight, close: closeFlow,
                            finish: returnToComposer, review: { swapReview(schedule, backTitle: $0) })
        case .review:
            swapReview(schedule, backTitle: "Swap days")
        }
    }

    private func swapReview(_ schedule: SwapSchedule, backTitle: LocalizedStringKey) -> SwapReview {
        SwapReview(schedule: schedule, nights: nights,
                   issue: schedule.firstConflict(in: nights)?.reason ?? connectionProblem ?? schedule.childSelectionProblem, error: errorText,
                   sending: sending, sendTitle: sendTitle(schedule), backTitle: backTitle,
                   send: { Task { await send() } }, close: closeFlow)
    }

    private func closeFlow() {
        guard !sending else { return }
        if let close { close() } else { dismiss() }
    }

    private var connectionProblem: String? {
        if !store.signedIn || store.role != "parent" || store.coParentID == nil { return "Connect a co-parent to send a swap request" }
        if let editing, let recorded = ScheduleRequestScope.recordedRecipientID(for: editing),
           !store.members.contains(where: { $0.id == recorded && $0.role == "parent" }) {
            return "The reviewing parent is no longer connected to this family."
        }
        if !store.online { return editing == nil ? "Reconnect to send this request." : "Reconnect to save your changes." }
        return nil
    }

    private func sendTitle(_ schedule: SwapSchedule) -> String {
        "Send request to " + schedule.otherName
    }

    private static func savedNights(for record: FamilyRecord) -> SwapNights? {
        // The draft can repair duplicate entries in a legacy leg. Any saved replacement
        // still has to pass the normal write validation for both recipients and all dates.
        SwapNights(payload: record.payload, takingParent: ScheduleRequestScope.senderID(for: record),
                   deduplicateForDisplay: true)
    }

    @MainActor private func send() async {
        guard !sending else { return }
        let current = schedule
        if let problem = connectionProblem ?? current.childSelectionProblem ?? current.firstConflict(in: nights)?.reason {
            errorText = problem
            return
        }
        let recipientID = editing.flatMap { ScheduleRequestScope.recipientID(for: $0, parents: current.parents) } ?? store.coParentID
        guard let child = children.first, let recipient = recipientID, !nights.taking.isEmpty, !nights.giving.isEmpty else { return }
        if let editing {
            guard let saved = Self.savedNights(for: editing),
                  saved != nights || Set(selectedIDs) != Set(ScheduleRequestScope.childIDs(in: editing)) else { return }
            guard let latest = store.records.first(where: { $0.id == editing.id }),
                  latest.revision == editing.revision, latest.payload["status"] == "pending",
                  (latest.payload["proposer"] ?? latest.author) == store.accountID,
                  latest.payload["recipient"].map({ $0 == recipient }) ?? true else {
                errorText = "This request has changed. Return to its details to see its current status."
                return
            }
        }
        sending = true
        do {
            var fields = try nights.fields(takerID: store.accountID, otherID: recipient)
            fields["type"] = "swap"
            fields["status"] = "pending"
            fields["title"] = "Swap days"
            fields["proposer"] = store.accountID
            fields["child"] = child.id
            fields["childIDs"] = String(decoding: try JSONEncoder().encode(children.map(\.id)), as: UTF8.self)
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            fields["childNames"] = String(decoding: try encoder.encode(current.childNames), as: UTF8.self)
            fields["baseRevision"] = counter?.payload["baseRevision"] ?? String(store.approvedRevision)
            fields["note"] = (editing ?? counter)?.payload["note"] ?? ""
            proposal.payload = fields
            try ScheduleRequestScope.recordCaregiverNames(in: &proposal, store: store)
            try await store.save(proposal)
            onSwapSent(current.otherName)
        } catch {
            errorText = error.localizedDescription
            sending = false
        }
    }
}

private enum SwapRoute: Hashable {
    case children, nights(SwapSide, chooseOtherSide: Bool), review
}
