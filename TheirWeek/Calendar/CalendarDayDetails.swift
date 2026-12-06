import SwiftUI

struct CalendarDayAssignment: Identifiable {
    let child: CustodySetupChild?
    let custody: DayCustody
    let days: FamilyDay
    var id: String { child?.id ?? "" }
    var pickupZone: TimeZone { custody.timeZone ?? days.calendar.timeZone }
}

extension FamilyCustodyStay {
    var firstChildID: String { children.first?.id ?? "" }

    private struct OvernightRange: Hashable {
        let owner: String
        let first: String
        let last: String?

        init(_ stay: FamilyCustodyStay) {
            owner = stay.stay.parentID
            first = stay.days.key(stay.stay.start)
            last = stay.stay.end.map(stay.days.key)
        }
    }

    /// Handoffs can differ even when the children spend exactly the same nights together.
    static func groupedByOvernight(_ stays: [Self], childOrder: [CustodySetupChild]) -> [Self] {
        let groups = Dictionary(grouping: stays, by: OvernightRange.init)
        var seen = Set<OvernightRange>()
        return stays.compactMap { stay in
            let range = OvernightRange(stay)
            guard seen.insert(range).inserted else { return nil }
            guard let matches = groups[range], matches.count > 1 else { return stay }
            let childIDs = Set(matches.flatMap { $0.children.map(\.id) })
            return Self(stay: stay.stay, days: stay.days, children: childOrder.filter { childIDs.contains($0.id) },
                        pickups: matches.flatMap(\.pickups))
        }
    }
}

struct CalendarDayDetails: View {
    @Environment(AppStore.self) private var store
    let date: Date
    let day: FamilyDay
    let assignments: [CalendarDayAssignment]
    let familyChildren: [CustodySetupChild]
    let combined: Bool
    let parents: [CalendarMonthParent]
    let events: [CalendarOccurrence]
    let setupTitle: (String) -> String?
    let presentingEditor: Bool
    let close: () -> Void
    let onConfirmedRequest: (AppConfirmation) -> Void
    let openSetup: (String) -> Void
    let addEvent: () -> Void
    let eventEditor: (CalendarOccurrence, @escaping (CGFloat) -> Void) -> CalendarEventEditor
    let previews: [FamilyStayPreview]
    let previewForSelectedChild: (CustodySetupChild) -> FamilyStayPreview?
    let deviceCycles: [String: CustodyCycle]
    @Binding var initialStayChildID: String?
    let pending: [FamilyRecord]

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale
    @State private var stayChildID: String?
    @State private var previewChildID: String?
    @State private var adjustingFromStay = false
    @State private var adjustmentFromDay: DayAdjustment?
    @State private var composerDetent: PresentationDetent = .medium
    @State private var handoffFittedHeight: CGFloat?
    @State private var handoffSessions: [HandoffOrigin: HandoffComposerSession] = [:]
    @State private var composerExpanded = false
    @State private var showingAdjustmentDestination = false
    @State private var submittedRequestID: String?
    @State private var pendingSwapHeight: CGFloat?
    @State private var requestFromDay: String?
    @State private var requestFromStay: String?
    @State private var editingEvent: CalendarOccurrence?
    @State private var eventFormHeight: CGFloat?
    @State private var heightBeforeDetail: (expanded: Bool, compact: PresentationDetent)?
    @State private var choosingUnscheduledChild = false
    @State private var dayExpanded = false
    @State private var stayExpanded = false
    @State private var dayHeaderHeight: CGFloat = 44
    @State private var daySummaryHeight: CGFloat?
    @State private var stayContentHeight: CGFloat?
    @State private var stayNavigationInset: CGFloat = 70
    @ScaledMetric(relativeTo: .body) private var estimatedStayLineHeight: CGFloat = 21
    private let sectionSpacing: CGFloat = 10
    private let dayTopInset: CGFloat = 18
    private let dayBottomInset: CGFloat = 6

    private var adjustingStay: Bool { adjustingFromStay || adjustmentFromDay != nil }

    private var childNameColor: Color {
        let palette = FamilySetupPalette(scheme: scheme, contrast: contrast)
        return contrast == .increased ? .primary : palette.secondaryInk
    }

    private func stayDetent(for stay: FamilyCustodyStay?) -> PresentationDetent {
        if typeSize.isAccessibilitySize { return .large }
        // Stay measures both the scrolling content and its pinned footer. The native
        // sheet supplies the bottom safe area and caps the height on smaller phones.
        if let measuredStayHeight { return .height(measuredStayHeight) }
        return initialStayDetent(for: stay)
    }

    private var measuredStayHeight: CGFloat? {
        stayContentHeight.map { ceil($0 + stayNavigationInset) + 6 }
    }

    private func initialStayDetent(for stay: FamilyCustodyStay?) -> PresentationDetent {
        if typeSize.isAccessibilitySize { return .large }
        // Fit the first navigation frame before the destination can report its
        // actual height. Longer names and extra lines are then measured in place.
        let pickups = stay?.pickups ?? []
        let childrenCount = stay?.children.count ?? 0
        let handoffHeight = pickups.reduce(CGFloat.zero) { height, entry in
            let lines = 2 + (entry.pickup.location == nil ? 0 : 1) + (entry.childIDs.count == childrenCount ? 0 : 1)
            return height + CGFloat(lines) * estimatedStayLineHeight + 28
        }
        let sectionSpace: CGFloat = pickups.isEmpty ? 0 : 24
        return .height(312 + sectionSpace + handoffHeight + CGFloat(stay.map { requests(for: $0).count } ?? 0) * 86)
    }

    private func dayHeight(for content: CGFloat) -> CGFloat {
        // The presentation supplies the bottom safe area and caps tall content to the device.
        ceil(dayTopInset + dayHeaderHeight + sectionSpacing + content + dayBottomInset)
    }

    var body: some View {
        let unassigned = assignments.filter { $0.custody.overnightOwner == nil }
        let children = assignments.compactMap(\.child)
        let separate = children.count > 1 && (previews.count > 1 || (!previews.isEmpty && !unassigned.isEmpty))
        let selectedChild = children.first(where: { $0.id == previewChildID }) ?? children.first
        let preview = separate ? selectedChild.flatMap(previewForSelectedChild) : previews.first
        let selector = separate ? StayChildSelector(children: children, selection: Binding(
            get: { selectedChild?.id ?? "" }, set: { previewChildID = $0 }
        )) : nil
        let shownUnassigned = separate ? unassigned.filter { $0.id == selectedChild?.id } : unassigned
        let compact: PresentationDetent = daySummaryHeight.map { .height(dayHeight(for: $0)) } ?? .medium
        let selectedStay = stayChildID.flatMap(stayForChild)
        let showingStay = stayChildID != nil
        let stayDetent = stayDetent(for: selectedStay)
        let fittedDetent = showingStay ? stayDetent : compact
        let showingEvent = editingEvent != nil
        let eventDetent = eventFormHeight.map { PresentationDetent.height($0) } ?? (dayExpanded ? .large : compact)
        let fullScreenDetail = submittedRequestID != nil || requestFromDay != nil || requestFromStay != nil
        // Each destination owns its preferred height. Pushing another destination must
        // not replace the user's compact/expanded choice for the screen underneath.
        let selectedHeight: PresentationDetent = {
            if let pendingSwapHeight { return .height(ceil(pendingSwapHeight)) }
            if fullScreenDetail { return .large }
            if showingEvent { return eventDetent }
            if adjustingStay {
                if showingAdjustmentDestination { return .large }
                return composerExpanded ? .large : composerDetent
            }
            return (showingStay ? stayExpanded : dayExpanded) ? .large : fittedDetent
        }()
        let selection = Binding<PresentationDetent>(get: { selectedHeight }, set: { chosen in
            guard pendingSwapHeight == nil, !fullScreenDetail, !showingEvent else { return }
            if adjustingStay {
                if !showingAdjustmentDestination { composerExpanded = chosen == .large }
            } else if heightBeforeDetail == nil, showingStay {
                stayExpanded = chosen == .large
            } else if heightBeforeDetail == nil, compact != .large {
                dayExpanded = chosen == .large
            }
        })
        let detents: Set<PresentationDetent>
        if let pendingSwapHeight {
            detents = [.height(ceil(pendingSwapHeight))]
        } else if submittedRequestID != nil {
            detents = [.large]
        } else if showingEvent {
            detents = [eventDetent]
        } else if adjustingStay {
            detents = showingAdjustmentDestination ? [.large] : [composerDetent, .large]
        } else {
            detents = [fittedDetent, .large]
        }
        let dayNavigation = NavigationStack {
            VStack(alignment: .leading, spacing: sectionSpacing) {
                header.onCalendarSheetHeightChange { dayHeaderHeight = $0 }
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let selector { selector }
                        if let preview {
                            let stay = preview.current
                            CalendarStayOverview(preview: preview, viewedOn: stay.days.date(day.key(date)) ?? date,
                                                 parents: parents, presentation: .day(showsChildren: selector == nil, adjust: store.role == "parent" ? {
                                openDayAdjustment(for: stay, compact: compact)
                            } : nil))
                        }
                        if !shownUnassigned.isEmpty { unassignedRows(shownUnassigned, compact: compact) }
                        ForEach(pending) { record in
                            ScheduleRequestRow(record: record, context: .day, distinguishesRequests: pending.count > 1) {
                                heightBeforeDetail = (dayExpanded, compact)
                                requestFromDay = $0
                            }
                        }
                        eventSection(compact: compact)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onCalendarSheetHeightChange { daySummaryHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .accessibilityIdentifier("calendar-day-content")
                .id(date)
            }
            .padding(.horizontal, 14)
            .padding(.top, dayTopInset)
            .padding(.bottom, dayBottomInset)
            .background {
                CalendarSheetOnAppearance { sheet in
                    if let id = initialStayChildID {
                        initialStayChildID = nil
                        if let stay = stayForChild(id) { openStay(stay); return }
                    }
                    if stayChildID == nil {
                        restoreHeightAfterDetail(in: sheet, compact: compact, measuredHeight: daySummaryHeight.map(dayHeight))
                    }
                }
            }
            .navigationTitle("Day")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: Binding(
                get: { editingEvent != nil },
                set: { if !$0 { editingEvent = nil } }
            )) {
                if let editingEvent {
                    eventEditor(editingEvent) { height in
                        if self.editingEvent?.id == editingEvent.id { eventFormHeight = height }
                    }
                    .toolbar(.visible, for: .navigationBar)
                }
            }
            .navigationDestination(item: $stayChildID) { id in
                if let preview = self.preview(for: id) {
                    let summary = preview.current
                    CalendarStayDetails(preview: preview, viewedOn: summary.days.date(day.key(date)) ?? date,
                                        parents: parents, deviceCycles: deviceCycles, pending: requests(for: summary), close: close, adjust: {
                        guard store.role == "parent" else { return }
                        heightBeforeDetail = (stayExpanded, stayDetent)
                        prepareAdjustment()
                        adjustingFromStay = true
                    }, openRequest: {
                        heightBeforeDetail = (stayExpanded, stayDetent)
                        requestFromStay = $0
                    }, contentHeight: { stayContentHeight = $0 })
                    .background {
                        CalendarSheetOnAppearance { sheet in
                            restoreHeightAfterDetail(in: sheet, compact: stayDetent, measuredHeight: measuredStayHeight)
                        }
                    }
                    .onGeometryChange(for: CGFloat.self, of: { ceil($0.safeAreaInsets.top) }) { inset in
                        if inset > 0 { stayNavigationInset = inset }
                    }
                    .toolbar(.visible, for: .navigationBar)
                    .requestFeedbackDestination(item: $requestFromStay) { id in
                        PendingScheduleRequestDetail(proposalID: id, backTitle: "Stay", back: { requestFromStay = nil }, close: close)
                    }
                    .navigationDestination(isPresented: $adjustingFromStay) {
                        composer(for: summary, childIDs: summary.children.map(\.id), fromStay: true)
                    }
                }
            }
            .requestFeedbackDestination(item: $requestFromDay) { id in
                PendingScheduleRequestDetail(proposalID: id, backTitle: "Day", back: { requestFromDay = nil }, close: close)
                    .toolbar(.visible, for: .navigationBar)
            }
            .navigationDestination(isPresented: Binding(get: { adjustmentFromDay != nil },
                                                       set: { if !$0 { adjustmentFromDay = nil } })) {
                if let origin = adjustmentFromDay {
                    composer(for: origin.stay, childIDs: origin.childIDs, fromStay: false)
                }
            }
        }
        return ZStack {
            if let submittedRequestID {
                NavigationStack {
                    PendingScheduleRequestDetail(proposalID: submittedRequestID, backTitle: nil, back: close, close: close)
                }
                .background {
                    CalendarSheetOnAppearance { sheet in
                        if store.records.first(where: { $0.id == submittedRequestID })?.payload["type"] == "swap" { return }
                        sheet.animateChanges {
                            sheet.detents = [.large()]
                            sheet.selectedDetentIdentifier = .large
                        }
                    }
                }
            } else { dayNavigation }
        }
        .accessibilityHidden(presentingEditor)
        .environment(\.fittedPendingSwapHeight, $pendingSwapHeight)
        .presentationDetents(detents, selection: selection)
        .presentationCornerRadius(pendingSwapHeight == nil ? nil : 26)
        .onChange(of: selectedStay?.stay.parentID) { _, parentID in
            if parentID == nil { stayChildID = nil }
        }
        .presentationDragIndicator(.visible)
        .presentationContentInteraction(.scrolls)
        .modalSheetSurface()
        .modalSheetBackdrop(isActive: !showingEvent && !adjustingStay && submittedRequestID == nil &&
                            requestFromDay == nil && requestFromStay == nil, onDismiss: close)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(day.format(date, style: .dateTime.weekday(.abbreviated).month(.abbreviated).day().locale(locale)))
                .font(.title2.bold())
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityLabel(day.fullDate(date))
                .accessibilityIdentifier("calendar-day-title")
            Spacer(minLength: 0)
            CalendarSheetCloseButton(action: close)
                .accessibilityIdentifier("calendar-day-close")
        }
    }

    private func displayName(_ child: CustodySetupChild) -> String {
        child.pickerName(in: familyChildren)
    }

    private func childNames(in entries: [CalendarDayAssignment]) -> [String] {
        entries.compactMap(\.child).map(displayName)
    }

    private func stayForChild(_ id: String) -> FamilyCustodyStay? {
        preview(for: id)?.current
    }

    private func preview(for childID: String) -> FamilyStayPreview? {
        previews.first { $0.current.firstChildID == childID || $0.current.children.contains { $0.id == childID } }
    }

    private func requests(for summary: FamilyCustodyStay) -> [FamilyRecord] {
        ScheduleRequestScope.pending(in: store.records, for: summary.stay, children: summary.children.map(\.id), day: summary.days)
    }

    private func openStay(_ stay: FamilyCustodyStay) {
        stayExpanded = false
        stayContentHeight = nil
        stayChildID = combined ? stay.firstChildID : assignments.first?.id ?? stay.firstChildID
    }

    private func restoreHeightAfterDetail(in sheet: UISheetPresentationController, compact: PresentationDetent,
                                          measuredHeight: CGFloat?) {
        guard !adjustingStay, editingEvent == nil, requestFromDay == nil, requestFromStay == nil,
              let previous = heightBeforeDetail else { return }
        let returnDetent = measuredHeight == nil ? previous.compact : compact
        let fittedID = sheet.detents.first { $0.identifier != .large }?.identifier
        sheet.animateChanges {
            // UIKit can retain the pre-pop detent even after SwiftUI has measured the shorter page.
            if returnDetent == .large {
                sheet.detents = [.large()]
            } else if let measuredHeight, let fittedID {
                sheet.detents = [.custom(identifier: fittedID) { min($0.maximumDetentValue, measuredHeight) }, .large()]
            }
            sheet.selectedDetentIdentifier = previous.expanded || returnDetent == .large ? .large : fittedID ?? .large
        }
        eventFormHeight = nil
        heightBeforeDetail = nil
    }

    private struct DayAdjustment {
        let stay: FamilyCustodyStay?
        let childIDs: [String]
    }

    private func openDayAdjustment(for stay: FamilyCustodyStay?, children: [String]? = nil, compact: PresentationDetent) {
        guard store.role == "parent" else { return }
        heightBeforeDetail = (dayExpanded, compact)
        prepareAdjustment()
        adjustmentFromDay = DayAdjustment(stay: stay, childIDs: stay?.children.map(\.id) ?? children ?? assignments.map(\.id))
    }

    private func prepareAdjustment() {
        composerDetent = typeSize.isAccessibilitySize ? .large : .medium
        handoffFittedHeight = nil
        composerExpanded = false
        showingAdjustmentDestination = false
    }

    private struct HandoffOrigin: Hashable {
        let day: String
        let stayStart: Date?
        let children: Set<String>
    }

    private func composer(for stay: FamilyCustodyStay?, childIDs: [String], fromStay: Bool) -> some View {
        let origin = HandoffOrigin(day: day.key(date), stayStart: fromStay ? stay?.stay.start : nil,
                                   children: Set(childIDs))
        return StaySwapEditor(childIDs: childIDs,
                       selectedNight: stay?.days.date(day.key(date)) ?? date,
                       zone: stay?.days.calendar.timeZone ?? day.calendar.timeZone,
                       handoffStay: stay, fromStay: fromStay,
                       handoffSession: Binding(get: { handoffSessions[origin] ?? HandoffComposerSession() },
                                               set: { handoffSessions[origin] = $0 }),
                       onHandoffSent: { record in
                           let recipientID = ScheduleRequestScope.recipientID(for: record, parents: parents)
                           let name = ScheduleRequestScope.participantName(recipientID, in: record, store: store) ?? "Co-parent"
                           onConfirmedRequest(record.payload["type"] == "overnight" ? .overnightSent(to: name) : .handoffSent(record, to: name))
                       }, backTitle: fromStay ? "Stay" : "Day", close: close,
                       openReceipt: { submittedRequestID = $0 }, onSwapSent: { onConfirmedRequest(.sent(to: $0)) }, layout: fitAdjustment)
            .toolbar(.visible, for: .navigationBar)
            .background {
                if let height = handoffFittedHeight, !showingAdjustmentDestination,
                   !composerExpanded, !typeSize.isAccessibilitySize {
                    CalendarSheetOnAppearance { sheet in
                        // A segment change reuses the navigation page. UIKit can keep the old
                        // compact height until a field sheet is dismissed. Fit the page on entry.
                        guard let id = sheet.detents.first(where: { $0.identifier != .large })?.identifier else { return }
                        sheet.animateChanges {
                            sheet.detents = [.custom(identifier: id) { min($0.maximumDetentValue, height) }, .large()]
                            sheet.selectedDetentIdentifier = id
                        }
                    }.id(height)
                }
            }
    }

    private func fitAdjustment(_ layout: SwapSheetLayout) {
        guard adjustingStay else { return }
        switch layout {
        case .composer(let height, let handoff):
            showingAdjustmentDestination = false
            if let height {
                let fitted = ceil(height + stayNavigationInset)
                composerDetent = typeSize.isAccessibilitySize ? .large : .height(fitted)
                handoffFittedHeight = handoff ? fitted : nil
            }
        case .expanded:
            showingAdjustmentDestination = true
        }
    }

    @ViewBuilder private func unassignedRows(_ group: [CalendarDayAssignment], compact: PresentationDetent) -> some View {
        let available = group.filter { setupTitle($0.id) != nil }
        let names = childNames(in: group).joined(separator: ", ")
        VStack(alignment: .leading, spacing: 3) {
            Text("No overnight assigned").font(.headline)
            if combined, !names.isEmpty { Text(names).font(.subheadline).foregroundStyle(childNameColor) }
        }
        if let first = group.first, store.signedIn, store.role == "parent", store.coParentID != nil {
            Button("Adjust schedule") { openDayAdjustment(for: nil, children: group.map(\.id), compact: compact) }
                .frame(minHeight: 44).accessibilityIdentifier("calendar-day-adjust-" + first.id)
        }
        if let first = available.first, let title = setupTitle(first.id) {
            let sameAction = available.allSatisfy { setupTitle($0.id) == title }
            Button(sameAction ? title : "Choose a schedule") {
                if available.count == 1 { openSetup(first.id) }
                else { choosingUnscheduledChild = true }
            }
            .frame(minHeight: 44)
            .confirmationDialog("Choose a child", isPresented: $choosingUnscheduledChild, titleVisibility: .visible) {
                ForEach(available) { entry in
                    Button(entry.child.map(displayName) ?? "") { openSetup(entry.id) }
                }
            }
        }
    }

    private func eventSection(compact: PresentationDetent) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            let heading = Text("Events").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .horizontal) {
                HStack {
                    heading.fixedSize()
                    Spacer(minLength: 8)
                    addEventButton.fixedSize()
                }
                VStack(alignment: .leading, spacing: 0) {
                    heading
                    addEventButton
                }
            }
            .padding(.horizontal, 4)
            if events.isEmpty {
                Text("No events scheduled")
                    .foregroundStyle(.secondary)
                    .dayInformationRow()
                    .dayCardSurface()
            } else {
                VStack(spacing: 0) {
                    ForEach(events) { event in
                        if event.id != events.first?.id { Divider().padding(.leading, DayCard.horizontalInset) }
                        eventButton(event, compact: compact)
                    }
                }
                .dayCardSurface()
            }
        }
    }

    @ViewBuilder private var addEventButton: some View {
        if store.role == "parent" {
            Button(action: addEvent) {
                Label("Add event", systemImage: "plus").frame(minHeight: 44)
            }
            .accessibilityIdentifier("calendar-day-add-event")
        }
    }

    private func eventButton(_ occurrence: CalendarOccurrence, compact: PresentationDetent) -> some View {
        let value = occurrence.value
        let names = value.affectedNames(in: familyChildren)
        let fullNames = names.formatted(.list(type: .and).locale(locale))
        let allChildren = names.count > 1 && names.count == familyChildren.count
        let audience = allChildren ? String(localized: "All children") : fullNames
        let summary = [eventTime(value), audience].filter { !$0.isEmpty }.joined(separator: " · ")
        return Button {
            heightBeforeDetail = (dayExpanded, compact)
            eventFormHeight = nil
            editingEvent = occurrence
        } label: {
            withDisclosureChevron {
                VStack(alignment: .leading, spacing: 2) {
                    Text(value.displayTitle).font(.body.weight(.medium))
                    Text(summary).font(.subheadline).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            }
            .dayInformationRow()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(value.displayTitle), \(summary), Edit event")
        .accessibilityValue(allChildren ? fullNames : "")
        .accessibilityIdentifier("calendar-day-event-" + occurrence.id)
    }

    private func withDisclosureChevron<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 0) {
            content()
            Spacer(minLength: 8)
            Image(systemName: "chevron.forward").font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.secondary).accessibilityHidden(true)
        }
    }

    private func eventTime(_ value: CalendarEventValue) -> String {
        if value.allDay { return "All day" }
        guard let first = day.date(value.date) else { return "" }
        let start = day.eventTime(on: first, minute: value.minute)
        let end = value.endingInstant(starting: first, day: day)
        if day.calendar.isDate(start, inSameDayAs: end) {
            return day.clock(start) + " – " + day.clock(end)
        }
        let style = Date.FormatStyle.dateTime.month(.abbreviated).day().hour().minute()
        return day.format(start, style: style) + " – " + day.format(end, style: style)
    }
}

extension DayStayHandoff {
    func pickupText(collector: String, source: String?, recipient: String, audience: String, day: FamilyDay)
        -> (heading: String, announcement: String) {
        let when = time.map { day.clock($0, in: zone) }
        let heading: String
        var sentence: String
        if direction == .dropoff {
            heading = when.map { String(localized: "\(collector) drops off at \($0)") }
                ?? String(localized: "\(collector) drops off")
            sentence = String(localized: "\(collector) drops off \(audience) with \(recipient)")
        } else {
            heading = when.map { String(localized: "\(collector) picks up at \($0)") }
                ?? String(localized: "\(collector) picks up")
            sentence = String(localized: "\(collector) picks up \(audience)")
            if let source { sentence = String(localized: "\(sentence) from \(source)") }
            if collectorID != recipientID { sentence = String(localized: "\(sentence) for \(recipient)") }
        }
        if let location { sentence = String(localized: "\(sentence) at \(location)") }
        if let when { sentence = String(localized: "\(sentence) at \(when)") }
        return (heading, sentence + ".")
    }
}

private enum DayCard {
    static let horizontalInset: CGFloat = 16
}

private extension View {
    func dayInformationRow() -> some View {
        padding(.horizontal, DayCard.horizontalInset).padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .contentShape(.rect)
    }

    func dayCardSurface() -> some View {
        background(ModalSheetColors.card, in: .rect(cornerRadius: 16))
    }
}

extension View {
    /// NavigationStack probes a newly presented sheet at a collapsed width. Wrapped text
    /// from that sizing pass would expand the native sheet before its iPhone layout arrives.
    func onCalendarSheetHeightChange(_ action: @escaping (CGFloat) -> Void) -> some View {
        onGeometryChange(for: CGFloat?.self) { proxy in
            proxy.size.width >= 200 ? ceil(proxy.size.height) : nil
        } action: { height in
            if let height { action(height) }
        }
    }
}

struct CalendarSheetOnAppearance: UIViewControllerRepresentable {
    var duringPresentation = false
    let action: (UISheetPresentationController) -> Void

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.duringPresentation = duringPresentation
        controller.action = action
    }

    final class Controller: UIViewController {
        var duringPresentation = false
        var action: ((UISheetPresentationController) -> Void)?

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            if duringPresentation, let sheet = enclosingSheetPresentation { action?(sheet) }
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            if let sheet = enclosingSheetPresentation { action?(sheet) }
        }
    }
}

struct CalendarSheetBackButton: View {
    let title: LocalizedStringKey
    let action: () -> Void

    init(_ title: LocalizedStringKey = "Day", action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "chevron.backward").accessibilityHidden(true)
                Text(title)
            }
            .frame(minHeight: 44)
        }
    }
}

struct CalendarSheetCloseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark").font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 28, height: 28)
                .background(.quaternary, in: .circle)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close")
    }
}
