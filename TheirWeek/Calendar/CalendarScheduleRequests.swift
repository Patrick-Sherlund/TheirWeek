import SwiftUI

struct SwapCalendarDestination: Equatable {
    let dateKey: String
    let childIDs: Set<String>
}

extension EnvironmentValues {
    @Entry var swapCalendarFocus: Binding<SwapCalendarDestination?>?
    @Entry var requestConfirmationOnReturn: Binding<AppConfirmation?>?
    @Entry var fittedPendingSwapHeight: Binding<CGFloat?>?

    var pendingSwapSheetHeight: (CGFloat?) -> Void {
        { [fittedPendingSwapHeight] in fittedPendingSwapHeight?.wrappedValue = $0 }
    }
}

extension AppConfirmation {
    static func sent(to recipient: String) -> Self {
        Self(text: String(localized: "Swap request sent to \(recipient)"), accessibilityID: "swap-sent-confirmation")
    }

    static func overnightSent(to recipient: String) -> Self {
        Self(text: "Overnight request sent to " + recipient, accessibilityID: "overnight-sent-confirmation")
    }

    static func handoffSent(_ record: FamilyRecord, to recipient: String) -> Self {
        let text = record.payload["overnightChanges"] != nil ? ScheduleRequestScope.typeName(for: record) + " request sent to " + recipient :
            record.payload["direction"] == "dropoff" ? String(localized: "Drop-off request sent to \(recipient)") :
            String(localized: "Pickup request sent to \(recipient)")
        return Self(text: text, accessibilityID: "handoff-sent-confirmation")
    }

    static func withdrawn(_ record: FamilyRecord) -> Self {
        let text: String = switch record.payload["type"] {
        case "swap": String(localized: "Swap request withdrawn")
        case "pickup": String(localized: "Pickup request withdrawn")
        case "handoff": record.payload["overnightChanges"] != nil ? ScheduleRequestScope.typeName(for: record) + " request withdrawn" : record.payload["direction"] == "dropoff" ? String(localized: "Drop-off request withdrawn") : String(localized: "Pickup request withdrawn")
        case "exception", "overnight": String(localized: "Overnight request withdrawn")
        case "cycle": String(localized: "Schedule change request withdrawn")
        default: String(localized: "Schedule request withdrawn")
        }
        return Self(text: text, accessibilityID: "request-withdrawn-confirmation")
    }
}

extension View {
    func fittingPendingSwapSheet(initialHeight: CGFloat? = nil) -> some View {
        modifier(PendingSwapSheetHost(initialHeight: initialHeight))
    }

    func requestFeedbackSheet<Item: Identifiable, SheetContent: View>(
        item: Binding<Item?>, onDismiss: @escaping () -> Void = {},
        @ViewBuilder content: @escaping (Item) -> SheetContent
    ) -> some View {
        modifier(RequestFeedbackSheet(item: item, onDismiss: onDismiss, sheetContent: content))
    }

    func requestFeedbackSheet<SheetContent: View>(
        isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> SheetContent
    ) -> some View {
        modifier(SwapSubmissionSheet(isPresented: isPresented) { _ in content() })
    }

    func requestFeedbackDestination<Item: Hashable, Destination: View>(
        item: Binding<Item?>, @ViewBuilder destination: @escaping (Item) -> Destination
    ) -> some View {
        modifier(RequestFeedbackDestination(item: item, destination: destination))
    }

    func swapSubmissionSheet<SheetContent: View>(
        isPresented: Binding<Bool>,
        @ViewBuilder content: @escaping (@escaping (AppConfirmation) -> Void) -> SheetContent
    ) -> some View {
        modifier(SwapSubmissionSheet(isPresented: isPresented, sheetContent: content))
    }
}

/// The navigation container owns the sheet. Only a visible pending night swap
/// supplies a fitted height. Its editor and other destinations can use full height.
private struct PendingSwapSheetHost: ViewModifier {
    @State private var height: CGFloat?

    init(initialHeight: CGFloat?) {
        _height = State(initialValue: initialHeight)
    }

    func body(content: Content) -> some View {
        content
            .environment(\.fittedPendingSwapHeight, $height)
            .presentationDetents([height.map { .height(ceil($0)) } ?? .large])
            .presentationCornerRadius(height == nil ? nil : 26)
    }
}

/// Wait for the presenting sheet or navigation page to finish returning before announcing success.
private struct ReturningRequestFeedback: DynamicProperty {
    @State var pending: AppConfirmation?
    @Environment(ConfirmationPresenter.self) private var presenter

    @MainActor func presentOnReturn() {
        guard let pending else { return }
        self.pending = nil
        presenter.show(pending)
    }
}

private struct RequestFeedbackSheet<Item: Identifiable, SheetContent: View>: ViewModifier {
    @Binding var item: Item?
    let onDismiss: () -> Void
    let sheetContent: (Item) -> SheetContent
    var feedback = ReturningRequestFeedback()

    func body(content: Content) -> some View {
        content
            .sheet(item: $item, onDismiss: {
                onDismiss()
                feedback.presentOnReturn()
            }) { item in
                sheetContent(item).environment(\.requestConfirmationOnReturn, feedback.$pending)
            }
    }
}

private struct RequestFeedbackDestination<Item: Hashable, Destination: View>: ViewModifier {
    @Binding var item: Item?
    let destination: (Item) -> Destination
    var feedback = ReturningRequestFeedback()

    func body(content: Content) -> some View {
        content
            .background {
                CalendarSheetOnAppearance { _ in feedback.presentOnReturn() }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .navigationDestination(item: $item) { item in
                destination(item).environment(\.requestConfirmationOnReturn, feedback.$pending)
            }
    }
}

private struct SwapSubmissionSheet<SheetContent: View>: ViewModifier {
    @Binding var isPresented: Bool
    let sheetContent: (@escaping (AppConfirmation) -> Void) -> SheetContent
    var feedback = ReturningRequestFeedback()

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isPresented, onDismiss: feedback.presentOnReturn) {
                sheetContent { confirmation in
                    feedback.pending = confirmation
                    isPresented = false
                }
                .environment(\.requestConfirmationOnReturn, feedback.$pending)
            }
    }
}

struct CalendarScheduleRequestList: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var openID: String?
    @State private var pendingSwap: FamilyRecord?
    @State private var filters = ScheduleHistoryFilters()
    @State private var expandedMonths: Set<String>?
    @State private var showingFilters = false

    var body: some View {
        let day = FamilyDay(zone: store.familyZone)
        let pending = ScheduleRequestScope.sortedPending(in: store.records, accountID: store.accountID,
                                                         parents: CalendarMonthParent.family(in: store), day: day)
        let reviews = store.initialRotationReviews
        let months = ScheduleRequestHistory.months(in: store.records, filters: filters, day: day)
        let showHistory = !months.isEmpty || filters.activeCount > 0
        NavigationStack {
            List {
                if !reviews.isEmpty || !pending.isEmpty {
                    Section("Pending") {
                        ForEach(reviews) { review in
                            InitialRotationReviewRow(review: review) { openID = $0 }
                                .listRowInsets(EdgeInsets()).listRowBackground(ModalSheetColors.card)
                        }
                        requestRows(pending)
                    }
                }
                if showHistory {
                    Section {
                        if months.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("No matching requests").foregroundStyle(.secondary)
                                Button("Clear filters") { apply(ScheduleHistoryFilters()) }
                                    .frame(minHeight: 44)
                                    .buttonStyle(.borderless)
                                    .accessibilityIdentifier("schedule-history-clear")
                            }
                            .listRowBackground(ModalSheetColors.card)
                        } else {
                            ScheduleMonthAccordion(months: months, expandedMonths: $expandedMonths,
                                                   identifier: "schedule-history-month-", minimumHeaderHeight: 50,
                                                   title: { month in
                                month.date.map { day.format($0, style: .dateTime.month(.wide).year().locale(locale)) }
                                    ?? String(localized: "Date unavailable")
                            }, countLabel: { $0.count == 1 ? Text("1 request") : Text("\($0.count) requests") }) { month in
                                historyRows(month, day: day)
                            }
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(ModalSheetColors.card)
                        }
                    } header: { historyHeading }
                }
            }
            .environment(\.defaultMinListRowHeight, 0)
            .scrollContentBackground(.hidden)
            .modalSheetPage()
            .overlay {
                if pending.isEmpty && reviews.isEmpty && !showHistory {
                    Text("No schedule requests yet").foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Schedule requests")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if openID == nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        CalendarSheetCloseButton { dismiss() }.accessibilityIdentifier("schedule-requests-close")
                    }.withoutSharedToolbarBackground()
                }
            }
            .requestFeedbackDestination(item: $openID) { id in
                PendingScheduleRequestDetail(proposalID: id, backTitle: "Requests", back: { openID = nil }, close: { dismiss() })
            }
            .requestFeedbackSheet(item: $pendingSwap) { record in
                ProposalDetail(proposalID: record.id)
            }
            .sheet(isPresented: $showingFilters) {
                ScheduleHistoryFilterSheet(filters: filters, children: store.children, apply: apply)
            }
        }
        .presentationDetents([.large])
        .modalSheetBackdrop(isActive: openID == nil && pendingSwap == nil && !showingFilters) { dismiss() }
        .presentationDragIndicator(.visible)
        .modalSheetSurface()
    }

    private var historyHeading: some View {
        HStack {
            Text("History").font(.headline).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            Button { showingFilters = true } label: {
                HStack(spacing: 5) {
                    Image(systemName: "line.3.horizontal.decrease.circle").accessibilityHidden(true)
                    Text(filters.activeCount == 0 ? "Filter" : "Filter (\(filters.activeCount))")
                }
                .font(.subheadline)
                .foregroundStyle(.tint)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Filter history")
            .accessibilityValue(filters.activeCount == 1 ? Text("1 active filter") : Text("\(filters.activeCount) active filters"))
            .accessibilityIdentifier("schedule-history-filter")
        }
        .textCase(nil)
        .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
    }

    private func historyRows(_ month: ScheduleHistoryMonth, day: FamilyDay) -> some View {
        ForEach(month.days) { group in
            if let date = group.date {
                let label = day.format(date, style: .dateTime.month(.abbreviated).day().locale(locale))
                Text("Resolved \(label)")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.top, 9)
                    .frame(minHeight: 30, alignment: .leading)
                    .overlay(alignment: .top) { VStack(spacing: 0) { Divider() }.padding(.horizontal, 14) }
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("schedule-history-day-" + group.id)
            }
            ForEach(group.records) { record in
                historyRow(record)
                    .overlay(alignment: .top) {
                        if record.id != group.records.first?.id {
                            VStack(spacing: 0) { Divider() }.padding(.leading, 58).padding(.trailing, 14)
                        }
                    }
            }
        }
    }

    private func apply(_ updated: ScheduleHistoryFilters) {
        guard updated != filters else { return }
        expandedMonths = nil
        filters = updated
    }

    @ViewBuilder private func historyRow(_ record: FamilyRecord) -> some View {
        if record.initialRotationReviewID != nil, let review = store.initialRotationReview(containingRecord: record.id) {
            InitialRotationReviewRow(review: review) { openID = $0 }
        } else {
            ScheduleRequestRow(record: record, context: .list) { openID = $0 }
        }
    }

    private func requestRows(_ records: [FamilyRecord]) -> some View {
        ForEach(records) { record in
            ScheduleRequestRow(record: record, context: .list) { id in
                if record.payload["type"] == "swap" && record.payload["status"] == "pending" {
                    pendingSwap = record
                } else {
                    openID = id
                }
            }
                .listRowInsets(EdgeInsets())
                .listRowBackground(ModalSheetColors.card)
        }
    }
}

struct ScheduleRequestRow: View {
    enum Context { case list, day, stay }
    let record: FamilyRecord
    let context: Context
    var distinguishesRequests = false
    let open: (String) -> Void
    @Environment(AppStore.self) private var store
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let kind = ScheduleRequestScope.typeName(for: record)
        let dates = ScheduleRequestScope.dateSummary(for: record, day: FamilyDay(zone: store.familyZone), locale: locale)
        let parents = CalendarMonthParent.family(in: store)
        let direction = ScheduleRequestScope.direction(for: record, accountID: store.accountID, parents: parents)
        let participants = ScheduleRequestScope.participants(for: record, store: store)
        let state = ScheduleRequestScope.statusLabel(for: record, parents: participants)
        let contextual = context == .day || context == .stay
        let type = contextual ? "Pending " + kind.lowercased() : kind
        let title = contextual && !distinguishesRequests ? type : [type, dates].filter { !$0.isEmpty }.joined(separator: " · ")
        let childIDs = ScheduleRequestScope.childIDs(in: record)
        let names = ScheduleRequestScope.childNames(for: record, children: store.children)
        let scope = childIDs.count > 1 ? "\(childIDs.count) children" : names.first ?? ""
        let pending = record.payload["status"] == "pending"
        let needsReview = pending && direction.isIncoming
        let status = pending ? (needsReview ? "Review" : "Pending") : state
        let counterpartID: String?
        let directionPrefix: String
        switch direction {
        case .outgoing(let recipientID): (counterpartID, directionPrefix) = (recipientID, "Sent to ")
        case .incoming(let senderID): (counterpartID, directionPrefix) = (senderID, "From ")
        case .other: (counterpartID, directionPrefix) = (ScheduleRequestScope.senderID(for: record), "From ")
        }
        let personID = contextual ? ScheduleRequestScope.recipientID(for: record, parents: parents) : counterpartID
        let name = ScheduleRequestScope.participantName(personID, in: record, store: store)
        let directionLabel = directionPrefix + (name ?? "Co-parent")
        let subtitleParts = contextual ? (distinguishesRequests ? [scope, state] : [state]) : [directionLabel, scope]
        let subtitle = subtitleParts.filter { !$0.isEmpty }.joined(separator: " · ")
        let namesSpoken = names.formatted(.list(type: .and).locale(locale))
        let label = contextual
            ? [title, distinguishesRequests ? "" : dates, namesSpoken, state]
            : [title, subtitle, names.count > 1 ? namesSpoken : "", status]
        let stacked = typeSize.isAccessibilitySize && !contextual
        let inHistory = context == .list && !pending
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5))
            : AnyLayout(HStackLayout(spacing: inHistory ? 6 : 10))
        return Button { open(record.id) } label: {
            CaregiverAvatarRow(personID: personID, name: name ?? "Co-parent", size: .primary) {
                layout {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(inHistory ? .callout.weight(.semibold) : .headline)
                        Text(subtitle).font(inHistory ? .footnote : .subheadline).foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: inHistory && !stacked ? .infinity : nil, alignment: .leading)
                    if !stacked && !inHistory { Spacer(minLength: 2) }
                    if contextual { SwapChevron() } else {
                        HStack(spacing: 4) {
                            Text(status).font(inHistory ? .footnote : .subheadline)
                            Image(systemName: "chevron.forward")
                                .font(.caption.weight(.semibold)).accessibilityHidden(true)
                        }
                        .foregroundStyle(needsReview ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        .fixedSize(horizontal: !stacked, vertical: true)
                    }
                }
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 14).padding(.vertical, inHistory ? 6 : 10)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .background(contextual ? ModalSheetColors.card : .clear, in: .rect(cornerRadius: 15))
        .accessibilityLabel(label.filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityIdentifier(identifier + record.id)
    }

    private var identifier: String {
        switch context {
        case .list: "schedule-request-"
        case .day: "calendar-day-pending-"
        case .stay: "calendar-stay-pending-"
        }
    }
}
