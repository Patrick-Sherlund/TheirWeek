import SwiftUI

/// Every entry point observes the same record, including updates from the other parent.
struct PendingScheduleRequestDetail: View {
    let proposalID: String
    let backTitle: LocalizedStringKey?
    let back: () -> Void
    let close: () -> Void
    @Environment(AppStore.self) private var store
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalSize
    @Environment(\.locale) private var locale
    @Environment(\.requestConfirmationOnReturn) private var confirmationOnReturn
    @State private var confirmingWithdrawal = false
    @State private var showCounter = false
    @State private var editingSwap: FamilyRecord?
    @State private var saving = false
    @State private var pendingDecision: (receipt: FamilyRecord, status: String)?
    @State private var withdrawalRetryRevision: Int?
    @State private var issue: String?

    private var record: FamilyRecord? { store.records.first { $0.kind == "proposal" && $0.id == proposalID } }
    private var day: FamilyDay { FamilyDay(zone: store.familyZone) }

    private var sheetTitle: LocalizedStringKey {
        if record?.payload["type"] == "swap" { return "Swap request" }
        if record?.payload["overnightChanges"] != nil { return "Request details" }
        if record?.payload["type"] == "handoff" {
            return record?.payload["direction"] == "dropoff" ? "Drop-off request" : "Pickup request"
        }
        if record?.payload["type"] == "cycle", record?.payload["status"] == "approved" { return "Schedule change" }
        return "Schedule request"
    }

    private var closesToOrigin: Bool {
        guard backTitle != nil, let record, record.payload["type"] == "swap",
              record.payload["status"] == "pending" else { return false }
        return ScheduleRequestScope.direction(for: record, accountID: store.accountID,
                                              parents: CalendarMonthParent.family(in: store)).isIncoming
    }

    var body: some View {
        Group {
            if record?.initialRotationReviewID != nil, let review = store.initialRotationReview(containingRecord: proposalID) {
                InitialRotationReviewPage(review: review, backTitle: backTitle, back: back, close: close)
                    .id(review.id)
            } else {
                ordinaryRequest
            }
        }
    }

    private var ordinaryRequest: some View {
        Group {
            if record?.initialRotationReviewID != nil {
                Text("The full schedule review is unavailable. Reopen Calendar when connected.").foregroundStyle(.secondary)
            } else if let record = pendingDecision?.receipt ?? record {
                request(record)
                    .onChange(of: record, initial: true) { _, displayed in
                        store.markHomeRequestOpened(displayed)
                    }
            } else {
                Text("This request is no longer available.").foregroundStyle(.secondary)
            }
        }
        .modalSheetPage()
        .navigationTitle(sheetTitle)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden()
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            if let backTitle {
                ToolbarItem(placement: .topBarLeading) {
                    CalendarSheetBackButton(typeSize.isAccessibilitySize ? "Back" : backTitle, action: back)
                        .accessibilityLabel(Text("Back to \(Text(backTitle))"))
                        .accessibilityIdentifier("schedule-request-back")
                }
                .withoutSharedToolbarBackground()
            }
            ToolbarItem(placement: .topBarTrailing) {
                CalendarSheetCloseButton(action: closeRequest)
                    .accessibilityIdentifier("schedule-request-close")
            }
            .withoutSharedToolbarBackground()
        }
        .disabled(saving)
        .interactiveDismissDisabled(saving || closesToOrigin)
        .modalSheetBackdrop(isActive: !showCounter && editingSwap == nil, onDismiss: closeRequest)
        .alert("Withdraw this request?", isPresented: $confirmingWithdrawal) {
            Button("Withdraw request", role: .destructive) {
                if let record { Task { await resolve(record, as: "withdrawn") } }
            }
            Button("Keep request", role: .cancel) {}
        }
        .accessibilityHidden(showCounter || editingSwap != nil)
        .swapSubmissionSheet(isPresented: $showCounter) { confirm in
            if let record { counterEditor(record, confirm: confirm) }
        }
        .navigationDestination(isPresented: Binding(get: { editingSwap != nil }, set: { presented in
            if !presented { editingSwap = nil }
        })) {
            if let original = editingSwap {
                StaySwapEditor(childIDs: ScheduleRequestScope.childIDs(in: original),
                               selectedNight: original.payload["start"].flatMap(day.date) ?? original.createdAt,
                               editing: original, close: { editingSwap = nil }, onSwapSent: { _ in editingSwap = nil })
            }
        }
        .onChange(of: record?.revision) {
            issue = nil
            withdrawalRetryRevision = nil
            confirmingWithdrawal = false
        }
        .onChange(of: record?.payload["status"]) { old, new in
            guard old == "pending", new != old, let record else { return }
            confirmingWithdrawal = false
            showCounter = false
            editingSwap = nil
            if pendingDecision?.status != new {
                let state = ScheduleRequestScope.statusLabel(for: record, parents: CalendarMonthParent.family(in: store))
                AccessibilityNotification.Announcement(state).post()
            }
        }
    }

    private func closeRequest() {
        guard !saving else { return }
        if closesToOrigin { back() } else { close() }
    }

    @ViewBuilder private func request(_ record: FamilyRecord) -> some View {
        if let plan = OvernightPlan(stored: record) {
            comparisonDetail(record, standalone: true) { byline, _, status in
                OvernightReviewContent(plan: plan, record: record, byline: byline, status: status)
            }
        } else if let terms = HandoffOvernightTerms(record: record, zone: store.familyZone) {
            comparisonDetail(record, standalone: false) { byline, senderID, status in
                HandoffOvernightReviewContent(terms: terms, byline: byline, bylinePerson: senderID, status: status)
            }
        } else {
            switch (record.payload["status"], record.payload["type"]) {
            case ("pending", "swap"):
                pendingSwapDetail(record)
            case ("approved", "swap"):
                AcceptedScheduleReceipt(record: record, cycle: nil)
            case ("approved", "cycle"):
                if let cycle = CustodyCycle.decode(record.payload) {
                    AcceptedScheduleReceipt(record: record, cycle: cycle)
                } else {
                    decisionDetail(record)
                }
            default:
                decisionDetail(record)
            }
        }
    }

    @ViewBuilder private func pendingSwapDetail(_ record: FamilyRecord) -> some View {
        let parents = ScheduleRequestScope.participants(for: record, store: store)
        let names = ScheduleRequestScope.givenNames(for: record, roster: store.children.map(CustodySetupChild.init))
        let senderID = ScheduleRequestScope.senderID(for: record)
        let reviewerID = ScheduleRequestScope.recipientID(for: record, parents: parents)
        if let requester = parents.first(where: { $0.id == senderID }),
           let reviewer = parents.first(where: { $0.id == reviewerID }),
           let plan = SwapReviewPlan(submitted: record, day: day, parents: parents, childNames: names.byID, deduplicateForDisplay: true) {
            let reviewing = reviewer.id == store.accountID
            let actionable = store.role == "parent" && (reviewing || requester.id == store.accountID)
            let stale = isStale(record)
            let invalid = SwapNights(payload: record.payload) == nil
            let feedback = issue ?? (!store.online ? "Reconnect to update this request." :
                reviewing && stale ? "The schedule has changed. Ask " + requester.name + " to update this request." :
                invalid ? "These nights need to be corrected before the swap can be accepted." : nil)
            CompactPendingSwap(record: record, plan: plan, requester: requester, reviewer: reviewer, day: day,
                               children: homeGivenNames(names.ordered, locale: locale), sentDate: sentDate(record),
                               reviewing: reviewing, actionable: actionable, editing: editingSwap != nil, enabled: store.online && !saving,
                               canAccept: !stale && !invalid, retryWithdrawal: withdrawalRetryRevision == record.revision,
                               feedback: feedback, primary: {
                if reviewing { Task { await resolve(record, as: "approved") } }
                else { editingSwap = record }
            }, secondary: {
                if reviewing { Task { await resolve(record, as: "declined") } }
                else { beginWithdrawal(record) }
            })
        } else {
            // Older incomplete records retain their existing recovery and withdrawal controls.
            decisionDetail(record)
        }
    }

    private func comparisonDetail<Content: View>(_ record: FamilyRecord, standalone: Bool,
        @ViewBuilder content: (String, String, String?) -> Content) -> some View {
        let parents = CalendarMonthParent.family(in: store)
        let pending = record.payload["status"] == "pending"
        let recipientID = ScheduleRequestScope.recipientID(for: record, parents: parents)
        let recipient = ScheduleRequestScope.participantName(recipientID, in: record, store: store) ?? "Co-parent"
        let senderID = ScheduleRequestScope.senderID(for: record)
        let sender = ScheduleRequestScope.participantName(senderID, in: record, store: store) ?? "Parent"
        let canRespond = pending && recipientID == store.accountID && store.role == "parent"
        let canWithdraw = pending && senderID == store.accountID && store.role == "parent"
        let validation: String? = {
            guard canRespond else { return nil }
            if standalone {
                do { try CustodyTimeline(records: store.records, zone: store.familyZone).validateOvernightRequest(record, children: store.children); return nil }
                catch { return error.localizedDescription }
            }
            return handoffProblem(record) ?? (isStale(record) ? "The approved schedule has changed. Ask the sender to submit a new request." : nil)
        }()
        let status = pending && canRespond ? nil : ScheduleRequestScope.statusLabel(for: record, parents: parents)
        let feedback = issue ?? validation ?? (!store.online ? "Reconnect to respond to this request." : nil)
        let overnightMessage = canRespond ? "Accepting updates the selected nights and their handoffs." : "The schedule changes when " + recipient + " accepts."
        let message = Text(feedback ?? (standalone ? overnightMessage : canRespond ? "Accepting updates both changes." : "Both changes take effect when " + recipient + " accepts."))
            .font(.subheadline).multilineTextAlignment(.center).frame(maxWidth: .infinity)
        let scrollActions = typeSize.isAccessibilitySize || verticalSize == .compact
        return VStack(spacing: 0) {
            ScrollView {
                content("Requested by " + sender, senderID, status)
                if let note = record.payload["note"], !note.isEmpty { Text(note).padding(.horizontal, 18) }
                if scrollActions && (canRespond || canWithdraw) {
                    VStack(spacing: 12) { message; if canRespond { declineCombined(record) } }.padding(.horizontal, 18).padding(.bottom, 12)
                }
            }
            if canRespond || canWithdraw {
                SwapRequestFooter(messageSpacing: 10, verticalInsets: .init(top: 6, leading: 0, bottom: 2, trailing: 0)) {
                    if !scrollActions { message }
                } action: {
                    if canRespond {
                        VStack(spacing: 6) {
                            Button("Accept request") { Task { await resolve(record, as: "approved") } }
                                .buttonStyle(PrimaryAction()).disabled(validation != nil || !store.online || saving)
                                .accessibilityHint("Apply the handoff and the overnight changes together.")
                                .accessibilityIdentifier("schedule-request-approve")
                            if !scrollActions { declineCombined(record) }
                        }
                    } else {
                        withdrawButton(record)
                    }
                }
            }
        }
        .toolbar {
            if canRespond, validation == nil || standalone {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Counterproposal") { showCounter = true }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("More request actions").accessibilityIdentifier("combined-request-actions")
                    .disabled(!store.online || saving)
                }
                .withoutSharedToolbarBackground()
            }
        }
    }

    private func declineCombined(_ record: FamilyRecord) -> some View {
        Button(role: .destructive) { Task { await resolve(record, as: "declined") } } label: {
            Text("Decline request").font(.headline).frame(maxWidth: .infinity, minHeight: 48)
                .background(ModalSheetColors.card, in: .rect(cornerRadius: 14))
        }
        .buttonStyle(.plain).foregroundStyle(.red).disabled(!store.online || saving)
        .accessibilityIdentifier("schedule-request-decline")
    }

    @ViewBuilder private func decisionDetail(_ record: FamilyRecord) -> some View {
        let currentParents = CalendarMonthParent.family(in: store)
        let senderID = ScheduleRequestScope.senderID(for: record)
        let recipientID = ScheduleRequestScope.recipientID(for: record, parents: currentParents)
        let recipient = ScheduleRequestScope.participantName(recipientID, in: record, store: store) ?? "Co-parent"
        let children = ScheduleRequestScope.childIDs(in: record)
        let names = ScheduleRequestScope.childNames(for: record, children: store.children)
        let namedChildren = Dictionary(zip(children, names), uniquingKeysWith: { first, _ in first })
        let parents = ScheduleRequestScope.participants(for: record, store: store)
        let isPending = record.payload["status"] == "pending"
        let isSender = senderID == store.accountID
        let canWithdraw = isSender && isPending && store.role == "parent"
        let incoming = ScheduleRequestScope.direction(for: record, accountID: store.accountID, parents: currentParents).isIncoming
        let plan = !isPending && record.payload["type"] == "swap"
            ? SwapReviewPlan(submitted: record, day: day, parents: parents, childNames: namedChildren) : nil
        let senderName = ScheduleRequestScope.participantName(senderID, in: record, store: store) ?? "Parent"
        let heading = if isPending && incoming && record.payload["type"] == "handoff" {
                          senderName + (record.payload["direction"] == "dropoff" ? " requested a drop-off change" : " requested a pickup change")
                      } else if isPending && incoming { "Review request" }
                      else { ScheduleRequestScope.statusLabel(for: record, parents: parents) }
        let title = Text(heading)
            .font(.title.bold())
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("schedule-request-status")
        let childLine = Text("For \(names.formatted(.list(type: .and).locale(locale)))")
            .foregroundStyle(.secondary).accessibilityIdentifier("schedule-request-children")
        let waitingStatus = HStack(spacing: 8) {
            title
            if isSender {
                Image(systemName: "clock").font(.headline).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        let pendingSwap = isPending && record.payload["type"] == "swap"
        let senderLine = CaregiverAvatarRow(personID: senderID, name: senderName, size: .compact,
                                            columnSize: pendingSwap ? .primary : nil) {
            Text("Sent by " + senderName + (sentDate(record).map { " · " + $0 } ?? ""))
                .foregroundStyle(.secondary).accessibilityIdentifier("schedule-request-sender")
        }
        let waitingSwap = isPending && ["swap", "handoff"].contains(record.payload["type"] ?? "") && !incoming
        let headerSpacing: (top: CGFloat, bottom: CGFloat, byline: CGFloat, children: CGFloat) =
            if pendingSwap { (12, 16, 12, 3) }
            else if waitingSwap && isSender { (24, 24, 16, 6) }
            else if waitingSwap { (22, 20, 14, 5) }
            else { (16, 16, 16, 6) }
        let header = VStack(alignment: .leading, spacing: 6) {
            if waitingSwap {
                VStack(alignment: .leading, spacing: headerSpacing.byline) {
                    let statusAndChildren = VStack(alignment: .leading, spacing: headerSpacing.children) {
                        waitingStatus
                        if !names.isEmpty { childLine }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    if let recipientID {
                        CaregiverAvatarRow(personID: recipientID, name: recipient, size: .primary, alignment: .top) {
                            statusAndChildren
                        }
                    } else {
                        statusAndChildren
                            .padding(.leading, pendingSwap ? ParentAvatar.Size.primary.diameter + ParentAvatar.Size.primary.gap : 0)
                    }
                    senderLine
                }
            } else {
                if isPending && isSender {
                    CaregiverAvatarRow(personID: recipientID, name: recipient, size: .primary) { waitingStatus }
                } else {
                    title
                }
                senderLine
                if !names.isEmpty {
                    childLine.padding(.leading, ParentAvatar.Size.compact.diameter + ParentAvatar.Size.compact.gap)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        Group {
            if let plan {
                SwapExchangeContent(plan: plan, day: day, childIDs: children, childNames: namedChildren,
                                    presentation: .recorded(historical: ScheduleRequestScope.isWithdrawnOrDeclinedSwap(record)),
                                    headerMargins: (headerSpacing.top, headerSpacing.bottom)) {
                    header
                } below: {
                    if let note = record.payload["note"], !note.isEmpty { Text(note) }
                    if typeSize.isAccessibilitySize, let issue {
                        Text(issue).accessibilityIdentifier("schedule-request-error")
                    }
                }
                .id(record.payload["status"])
            } else {
                ScrollView {
                    let sectionSpacing: CGFloat = 18
                    VStack(alignment: .leading, spacing: sectionSpacing) {
                        header
                            .padding(.bottom, waitingSwap ? headerSpacing.bottom - sectionSpacing : 0)
                        proposalTerms(record)
                        if let note = record.payload["note"], !note.isEmpty { Text(note) }
                        if typeSize.isAccessibilitySize {
                            if canWithdraw { senderMessage(recipient: recipient) }
                            else { responseActions(record) }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, waitingSwap ? headerSpacing.top : 20)
                    .padding(.bottom, 20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if canWithdraw {
                SwapRequestFooter {
                    if !typeSize.isAccessibilitySize { senderMessage(recipient: recipient) }
                } action: {
                    withdrawButton(record)
                }
            } else if !typeSize.isAccessibilitySize && (isPending || issue != nil) {
                responseActions(record)
                    .padding(.horizontal, 20).padding(.vertical, 10)
                    .background(ModalSheetColors.surface)
                    .confirmationActionBar()
            }
        }
    }

    private func withdrawButton(_ record: FamilyRecord) -> some View {
        Button(withdrawalRetryRevision == record.revision ? "Retry withdrawal" : "Withdraw request", role: .destructive) {
            beginWithdrawal(record)
        }
            .buttonStyle(PrimaryAction(outline: record.payload["type"] == "swap" ? .accent : nil))
            .disabled(!store.online || saving)
            .accessibilityIdentifier("schedule-request-withdraw")
    }

    private func beginWithdrawal(_ record: FamilyRecord) {
        if withdrawalRetryRevision == record.revision {
            Task { await resolve(record, as: "withdrawn") }
        } else {
            confirmingWithdrawal = true
        }
    }

    private func handoffProblem(_ record: FamilyRecord) -> String? {
        guard record.payload["type"] == "handoff" else { return nil }
        let children = Set(ScheduleRequestScope.childIDs(in: record))
        guard !children.isEmpty, children.isSubset(of: Set(store.children.map(\.id))) else {
            return "A child on this handoff is no longer in the family. Review the handoff in Calendar."
        }
        let counterpart = record.payload[record.payload["direction"] == "dropoff" ? "destination" : "source"]
        guard let adult = record.payload["replacement"], adult != counterpart,
              store.members.contains(where: { $0.familyID == store.familyID && $0.id == adult }) else {
            return "The proposed adult is no longer available for this handoff."
        }
        do {
            try CustodyTimeline(records: store.records, zone: store.familyZone).validateHandoffRequest(record)
            return nil
        } catch { return error.localizedDescription }
    }

    private func isStale(_ record: FamilyRecord) -> Bool {
        Int(record.payload["baseRevision"] ?? "") != store.approvedRevision
    }

    private func sentDate(_ record: FamilyRecord) -> String? {
        let date = record.payload["submittedAt"].flatMap {
            (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse($0)) ??
                (try? Date.ISO8601FormatStyle().parse($0))
        }
        // The creation date identifies an original offer. A revised legacy offer
        // can come from the original author again after multiple counteroffers.
        let original = record.revision == 1 && ScheduleRequestScope.senderID(for: record) == record.author
        guard let date = date ?? (original ? record.createdAt : nil) else { return nil }
        let style = Date.FormatStyle.dateTime.month(.abbreviated).day().locale(locale)
        return day.format(date, style: day.calendar.isDate(date, equalTo: .now, toGranularity: .year) ? style : style.year())
    }

    private func senderMessage(recipient: String) -> some View {
        VStack(spacing: 6) {
            Text("The schedule changes when \(recipient) accepts.")
            if let issue { Text(issue).accessibilityIdentifier("schedule-request-error") }
            if !store.online { Text("Reconnect to withdraw this request.") }
        }
        .font(.subheadline)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func responseActions(_ record: FamilyRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let issue { Text(issue).font(.subheadline).accessibilityIdentifier("schedule-request-error") }
            if record.payload["status"] == "pending", store.role == "parent" {
                if store.accountID == ScheduleRequestScope.recipientID(for: record, parents: CalendarMonthParent.family(in: store)) {
                    if record.payload["type"] == "swap" {
                        Text("The saved exchange is incomplete. Ask the sender to create a new request.")
                    } else if let message = handoffProblem(record) {
                        Text(message).font(.subheadline)
                    } else if isStale(record) {
                        Text("The approved schedule has changed. Ask the sender to submit a new request.")
                            .font(.subheadline)
                    } else {
                        let acceptTitle = record.payload["type"] == "handoff" ?
                            (record.payload["direction"] == "dropoff" ? "Accept drop-off change" : "Accept pickup change") : "Approve"
                        Button(acceptTitle) { Task { await resolve(record, as: "approved") } }
                            .buttonStyle(PrimaryAction()).accessibilityIdentifier("schedule-request-approve")
                        Button("Counterproposal") { showCounter = true }.frame(minHeight: 44)
                    }
                    Button("Decline", role: .destructive) { Task { await resolve(record, as: "declined") } }
                        .frame(minHeight: 44).accessibilityIdentifier("schedule-request-decline")
                }
                if !store.online { Text("Reconnect to respond to this request.").font(.subheadline) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(!store.online || saving)
    }

    @ViewBuilder private func proposalTerms(_ record: FamilyRecord) -> some View {
        let p = record.payload
        if p["type"] == "handoff", let current = HandoffValues(proposal: record, current: true),
           let proposed = HandoffValues(proposal: record) {
            let dropoff = p["direction"] == "dropoff"
            let civil = FamilyDay(zone: p["handoffZone"].flatMap(TimeZone.init(identifier:)) ?? store.familyZone)
            VStack(alignment: .leading, spacing: 12) {
                handoffTerms(current, title: dropoff ? "Original drop-off" : "Original pickup", dropoff: dropoff, day: civil, record: record)
                Divider()
                let accepted = p["status"] == "approved"
                handoffTerms(proposed, title: dropoff ? (accepted ? "Accepted drop-off" : "Proposed drop-off") :
                    (accepted ? "Accepted pickup" : "Proposed pickup"), dropoff: dropoff, day: civil, record: record)
            }
            .padding(16).background(ModalSheetColors.card, in: .rect(cornerRadius: 14))
        } else if let cycle = CustodyCycle.decode(p), let start = cycle.days.date(cycle.anchor) {
            LabeledContent("Pattern", value: cycle.pattern.rawValue)
            if let minute = cycle.handoffMinute {
                LabeledContent("Recurring handoff", value: cycle.days.clock(cycle.days.time(on: start, minute: minute)))
            }
            if let minute = cycle.initialPickupMinute {
                LabeledContent("First-day pickup", value: cycle.days.shortDate(start) + " · " + cycle.days.clock(cycle.days.time(on: start, minute: minute)))
            }
            Text("Proposed cycle").font(.headline)
            caregiverValues((0..<cycle.cycleLength).map { offset in
                let date = cycle.days.adding(offset, to: start)
                return (cycle.days.shortDate(date), cycle.holder(on: date))
            }, record: record)
        } else if p["type"] == "pickup", let date = p["start"].flatMap(day.date), let minute = Int(p["pickupMinute"] ?? "") {
            LabeledContent("Pickup", value: day.shortDate(date) + " · " + day.clock(day.time(on: date, minute: minute)))
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    Text("Pickup by").fixedSize()
                    Spacer(minLength: 0)
                    caregiver(p["replacement"], record: record).fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Pickup by")
                    caregiver(p["replacement"], record: record)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            if let location = p["location"], !location.isEmpty { LabeledContent("Location", value: location) }
        } else if p["type"] == "exception", let start = p["start"].flatMap(day.date) {
            LabeledContent("Nights", value: day.swapDateRange(from: start, through: p["end"].flatMap(day.date) ?? start, locale: locale))
            let proposed = (String(localized: "Proposed parent"), p["replacement"])
            if p["status"] == "pending" {
                let custody = FamilyCalendarData.custody(on: start, child: p["child"] ?? "", records: store.records, zone: store.familyZone)
                caregiverValues([(String(localized: "Currently on first day"), custody.overnightOwner), proposed], record: record)
            } else {
                caregiverValues([proposed], record: record)
            }
        } else { Text("Request details are unavailable.").foregroundStyle(.secondary) }
    }

    private func handoffTerms(_ values: HandoffValues, title: String, dropoff: Bool, day: FamilyDay,
                              record: FamilyRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            if let date = day.date(values.date) {
                let clock = values.minute.map { day.clock(day.time(on: date, minute: $0), in: day.calendar.timeZone) }
                Text(day.fullDate(date) + " · " + (clock ?? "Time not set"))
            }
            if !values.location.isEmpty { Text(values.location).foregroundStyle(.secondary) }
            LabeledContent(dropoff ? "Drop-off by" : "Pickup by") {
                caregiver(values.actorID, record: record)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func caregiverValues(_ rows: [(label: String, id: String?)], record: FamilyRecord) -> some View {
        ViewThatFits(in: .horizontal) {
            caregiverRows(rows, record: record, stacked: false)
            caregiverRows(rows, record: record, stacked: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func caregiverRows(_ rows: [(label: String, id: String?)], record: FamilyRecord, stacked: Bool) -> some View {
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                             : AnyLayout(ReceiptColumns(spans: [1, 1]))
        return VStack(alignment: .leading, spacing: 18) {
            ForEach(rows.indices, id: \.self) { index in
                let row = rows[index]
                layout {
                    Text(row.label)
                        .fixedSize(horizontal: !stacked, vertical: true)
                        .padding(.trailing, stacked ? 0 : 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    caregiver(row.id, record: record)
                        .fixedSize(horizontal: !stacked, vertical: true)
                        .padding(.leading, stacked ? 0 : 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    @ViewBuilder private func caregiver(_ id: String?, record: FamilyRecord) -> some View {
        if let id, !id.isEmpty {
            let name = ScheduleRequestScope.participantName(id, in: record, store: store) ?? "Parent"
            CaregiverAvatarRow(personID: id, name: name) { Text(name) }
        } else {
            Text("Unscheduled")
        }
    }

    @ViewBuilder private func counterEditor(_ record: FamilyRecord, confirm: @escaping (AppConfirmation) -> Void) -> some View {
        let start = day.date(record.payload["start"] ?? "") ?? .now
        switch record.payload["type"] {
        case "cycle": ScheduleEditor(counter: record)
        case "swap":
            StaySwapEditor(childIDs: ScheduleRequestScope.childIDs(in: record), selectedNight: start, counter: record,
                           onSwapSent: { confirm(.sent(to: $0)) })
        case "overnight":
            StaySwapEditor(childIDs: ScheduleRequestScope.childIDs(in: record), selectedNight: start, counter: record,
                onHandoffSent: { _ in confirm(.overnightSent(to: store.custodyName(store.coParentID ?? ""))) }, onSwapSent: { _ in })
        case "handoff":
            let ids = ScheduleRequestScope.childIDs(in: record)
            let timeline = CustodyTimeline(records: store.records, zone: store.familyZone)
            let handoffs = timeline.handoffs(on: record.payload["currentDate"] ?? "", childIDs: ids)
            NavigationStack {
                if let occurrence = handoffs.first(where: { $0.matches(record) }) {
                    ScheduledHandoffEditor(occurrence: occurrence, preselected: ids, related: handoffs,
                        backTitle: "Request", back: { showCounter = false }, close: { showCounter = false },
                        counter: record, onSent: { confirm(.handoffSent($0, to: store.custodyName(store.coParentID ?? ""))) })
                } else {
                    Text("This handoff has changed. Reopen it from Calendar.")
                        .swapNavigation(title: "Handoff", backTitle: "Request", backAction: { showCounter = false }, close: { showCounter = false })
                }
            }
            .modalSheetSurface()
        case "pickup":
            NavigationStack {
                PickupRequestEditor(childIDs: ScheduleRequestScope.childIDs(in: record), date: start, counter: record,
                                    back: { showCounter = false }, onSent: { _ in showCounter = false })
            }
            .modalSheetSurface()
        default:
            ChangeRequestEditor(child: record.payload["child"] ?? "", counter: record, start: start,
                                end: day.date(record.payload["end"] ?? "") ?? start,
                                replacement: record.payload["replacement"] ?? store.accountID)
        }
    }

    private func resolve(_ record: FamilyRecord, as status: String) async {
        guard !saving, let latest = self.record, latest.revision == record.revision,
              latest.payload["status"] == "pending" else { return }
        saving = true
        defer { saving = false }
        var decision = record
        decision.payload["status"] = status
        let accepting = status == "approved" && ["swap", "handoff", "overnight"].contains(record.payload["type"] ?? "")
        let withdrawing = status == "withdrawn"
        // Keep the pending receipt on screen until its confirmed decision returns to the origin.
        if accepting || withdrawing { pendingDecision = (record, status) }
        issue = nil
        do {
            try await store.save(decision)
            if withdrawing, self.record?.payload["status"] == "withdrawn" {
                confirmationOnReturn?.wrappedValue = .withdrawn(record)
                back()
            } else if accepting, let accepted = self.record, accepted.payload["status"] == "approved" {
                if accepted.payload["type"] == "overnight" {
                    confirmationOnReturn?.wrappedValue = AppConfirmation(text: "Overnight change accepted", accessibilityID: "overnight-accepted-confirmation")
                } else if accepted.payload["type"] == "handoff" {
                    let text = accepted.payload["overnightChanges"] != nil ? ScheduleRequestScope.typeName(for: accepted) + " change accepted" :
                        (accepted.payload["direction"] == "dropoff" ? "Drop-off change accepted" : "Pickup change accepted")
                    confirmationOnReturn?.wrappedValue = AppConfirmation(text: text, accessibilityID: "handoff-accepted-confirmation")
                } else {
                    let count = AcceptedScheduleDates(record: accepted, day: day).nights.count
                    let message = "Swap accepted · \(count) \(count == 1 ? "night" : "nights") updated."
                    confirmationOnReturn?.wrappedValue = AppConfirmation(text: message, accessibilityID: "swap-accepted-confirmation")
                }
                back()
            } else {
                pendingDecision = nil
            }
        }
        catch {
            pendingDecision = nil
            // The refreshed record may already show the winning decision from another device.
            if let latest = self.record, latest.payload["status"] == "pending" {
                issue = error.localizedDescription
                if withdrawing, latest.revision == record.revision { withdrawalRetryRevision = record.revision }
            }
        }
    }
}

private struct CompactPendingSwap: View {
    let record: FamilyRecord
    let plan: SwapReviewPlan
    let requester: CalendarMonthParent
    let reviewer: CalendarMonthParent
    let day: FamilyDay
    let children: String
    let sentDate: String?
    let reviewing: Bool
    let actionable: Bool
    let editing: Bool
    let enabled: Bool
    let canAccept: Bool
    let retryWithdrawal: Bool
    let feedback: String?
    let primary: () -> Void
    let secondary: () -> Void

    @Environment(\.pendingSwapSheetHeight) private var reportHeight
    @State private var expanded = false
    @State private var bodyHeight: CGFloat = 0
    @State private var navigationInset: CGFloat = 54

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                sheetContent
            }
            .scrollBounceBehavior(.basedOnSize)
            .accessibilityIdentifier("swap-review-scroll")
            .onChange(of: record.revision) {
                guard reviewing else { return }
                // Bring the actual revised terms back into view before the next decision.
                reader.scrollTo("swap-summary", anchor: .top)
                AccessibilityNotification.Announcement("\(requester.name) updated the swap. Review the revised nights.").post()
            }
        }
        .onGeometryChange(for: CGFloat.self) { ceil($0.safeAreaInsets.top) } action: { inset in
            if inset > 0 { navigationInset = inset }
        }
        .onChange(of: bodyHeight + navigationInset, initial: true) { _, _ in fitSheet() }
        .onChange(of: editing) { _, _ in fitSheet() }
        .onAppear { fitSheet() }
        .onDisappear { if !editing { reportHeight(nil) } }
    }

    private func fitSheet() {
        if bodyHeight > 0 && !editing { reportHeight(bodyHeight + navigationInset) }
    }

    private var sheetContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            PendingSwapCalendarCard(record: record, plan: plan, requester: requester, reviewer: reviewer,
                                    day: day, expanded: $expanded,
                                    receipt: .init(reviewing: reviewing, children: children, sentDate: sentDate))
                .padding(.horizontal, 12)
                .padding(.top, 5)
                .id("swap-summary")
            if let note = record.payload["note"], !note.isEmpty {
                Text(note).font(.subheadline).padding(.horizontal, 20).padding(.top, 12)
            }
            if let feedback {
                Text(feedback).font(.subheadline)
                    .padding(.horizontal, 20).padding(.top, 12)
                    .accessibilityIdentifier("schedule-request-error")
            }
            if actionable {
                actions.padding(.horizontal, 20).padding(.top, 18)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 9)
        .onCalendarSheetHeightChange { bodyHeight = $0 }
    }

    private var actions: some View {
        VStack(spacing: 10) {
            Button(reviewing ? "Accept request" : "Edit request", action: primary)
                .buttonStyle(PrimaryAction(.request)).disabled(reviewing && !canAccept)
                .accessibilityIdentifier(reviewing ? "schedule-request-approve" : "schedule-request-edit")
            Button(reviewing ? "Decline request" : retryWithdrawal ? "Retry withdrawal" : "Withdraw request",
                   role: .destructive, action: secondary)
                .buttonStyle(PrimaryAction(.request, outline: .accent))
                .accessibilityIdentifier(reviewing ? "schedule-request-decline" : "schedule-request-withdraw")
        }
        .disabled(!enabled)
    }
}
