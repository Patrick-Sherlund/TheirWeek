import SwiftUI

/// Wakes at midnight in the displayed calendar, including when its zone differs from the phone's.
private struct CalendarDayClock: ViewModifier {
    @Binding var now: Date
    let calendar: Calendar
    @Environment(\.scenePhase) private var phase
    @State private var revision = 0

    private struct Refresh: Equatable {
        let phase: ScenePhase
        let zone: TimeZone
        let revision: Int
    }

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)
                .merge(with: NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange))
                .receive(on: RunLoop.main)) { _ in revision += 1 }
            .task(id: Refresh(phase: phase, zone: calendar.timeZone, revision: revision)) {
                guard phase == .active else { return }
                while !Task.isCancelled {
                    let instant = DevelopmentFixture.calendarNow
                    now = instant
                    guard let midnight = calendar.dateInterval(of: .day, for: instant)?.end else { return }
                    do { try await Task.sleep(for: .seconds(midnight.timeIntervalSince(instant))) }
                    catch { return }
                }
            }
    }
}

extension View {
    func refreshCalendarDate(_ now: Binding<Date>, in calendar: Calendar) -> some View {
        modifier(CalendarDayClock(now: now, calendar: calendar))
    }
}

enum CalendarDisplayMode: String, CaseIterable {
    case month = "Month", week = "Week"
}

/// Civil keys keep navigation on the same calendar dates when the display time zone changes.
struct CalendarBrowsingState {
    var mode = CalendarDisplayMode.month
    var monthKey = DevelopmentFixture.calendarPreviewMonth
    var selectedDateKey: String?
    /// Empty follows the whole family. A receipt can focus the calendar on specific siblings.
    var childScope: Set<String> = []
    var filter = "All"
    var eventToReveal: CalendarWeekEventAnchor?
}

private enum CalendarModal: Identifiable {
    case schedule(child: String, individualSetup: Bool = false), event(date: String), proposal(String), requestList, request
    case existingEvent(CalendarOccurrence)
    case export(CalendarEventValue, key: String)
    var id: String {
        switch self {
        case .schedule(let child, _): "schedule-" + child
        case .event(let date): "new-event-" + date
        case .existingEvent(let event): "event-" + event.id
        case .proposal(let id): "proposal-" + id
        case .requestList: "schedule-requests"
        case .request: "request"
        case .export(_, let key): "export-" + key
        }
    }
}

struct CalendarScreen: View {
    static let surfaceInset: CGFloat = 16

    @Environment(AppStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Binding var swapDestination: SwapCalendarDestination?
    @Binding var browsing: CalendarBrowsingState
    @State private var calendarNow = DevelopmentFixture.calendarNow
    @State private var dayOpen = false
    @State private var detailDateKey: String?
    @State private var initialStayChildID: String?
    @State private var weekSwapDestinationRevision = 0
    @State private var dayModal: CalendarModal?
    @State private var modal: CalendarModal?
    @State private var hasFamilySetupDraft = false
    @State private var deviceSchedules = [String:ScheduleDraft]()
    @State private var shareError: String?
    @State private var monthTurn: CalendarPageTurn<CalendarMonth>?

    private var familyDay: FamilyDay { FamilyDay(zone: store.familyZone) }
    private var scheduleDay: FamilyDay {
        familyDay.custodyDisplayCalendar(for: visibleChildren.map(\.id), deviceCycle: deviceCycle(for:))
    }
    private var day: FamilyDay { browsing.mode == .week ? familyDay : scheduleDay }
    private var familyChildren: [CustodySetupChild] { store.children.map(CustodySetupChild.init) }
    private var visibleChildren: [CustodySetupChild] {
        browsing.childScope.isEmpty ? familyChildren : familyChildren.filter { browsing.childScope.contains($0.id) }
    }
    private var childID: String { browsing.childScope.count == 1 ? browsing.childScope.first ?? "" : "" }
    // Single-child actions need a specific child, including in a family of one.
    private var child: String { childID.isEmpty && store.children.count == 1 ? store.children[0].id : childID }
    private var localSchedule: ScheduleDraft? { localSchedule(for: child) }
    private func localSchedule(for id: String) -> ScheduleDraft? {
        guard store.role == "parent", !store.hasApprovedCustody(for: id) else { return nil }
        return deviceSchedules[id] ?? deviceSchedules[""]
    }
    private func deviceCycle(for id: String) -> CustodyCycle? {
        localSchedule(for: id)?.cycle(parent: store.accountID, coParent: store.coParentID ?? "co-parent")
    }
    private var localCycle: CustodyCycle? { deviceCycle(for: child) }
    private func cycles(for children: [CustodySetupChild]) -> [String: CustodyCycle] {
        var result = [String: CustodyCycle]()
        for id in children.isEmpty ? [""] : children.map(\.id) {
            result[id] = deviceCycle(for: id)
        }
        return result
    }

    private var timeline: CustodyTimeline { CustodyTimeline(records: store.records, zone: store.familyZone) }
    private var selectedDate: Date? { browsing.selectedDateKey.flatMap(day.date) }
    private var selected: Date { selectedDate ?? calendarNow }
    private var current: DayCustody { timeline.custody(on: selected, child: child, device: localCycle) }
    private var detailDate: Date { detailDateKey.flatMap(day.date) ?? selected }
    private var events: [CalendarOccurrence] {
        let ids = Set(visibleChildren.map(\.id))
        let selectedDay = day.key(detailDate)
        let combined = childID.isEmpty && ids.count > 1
        return store.records.filter { $0.kind == "event" }
            .flatMap { EventSchedule.occurrences(on: detailDate, in: $0, day: day) }
            .filter { occurrence in occurrence.value.includes(anyOf: ids) }
            .sorted { first, second in
                // Lead the family sheet with today's occasions ahead of ongoing all-day spans.
                if combined && first.value.allDay && second.value.allDay {
                    let firstStartsToday = first.value.date == selectedDay
                    let secondStartsToday = second.value.date == selectedDay
                    if firstStartsToday != secondStartsToday { return firstStartsToday }
                }
                return (first.value.allDay ? -1 : first.value.minute, first.value.title, first.id) <
                    (second.value.allDay ? -1 : second.value.minute, second.value.title, second.id)
            }
    }
    private var pending: [FamilyRecord] {
        let ids = Set(visibleChildren.map(\.id))
        return store.records.filter { $0.kind == "proposal" && $0.payload["status"] == "pending" && !ids.isDisjoint(with: ScheduleRequestScope.childIDs(in: $0)) }
            .sorted { $0.createdAt > $1.createdAt }
    }
    private var showsCustody: Bool { ["All", "Custody"].contains(browsing.filter) }
    private var pendingCycle: FamilyRecord? { pending.first { $0.payload["type"] == "cycle" } }

    // Retry only a submission explicitly made by this parent, with its original request ID.
    private var failedSubmissions: [ScheduleDraft] {
        guard store.signedIn, store.role == "parent", let recipient = store.coParentID else { return [] }
        return visibleChildren.compactMap { child in
            guard let plan = localSchedule(for: child.id), plan.childID == child.id,
                  let attempt = plan.shareAttempt, attempt.failure != nil,
                  attempt.record.familyID == store.familyID, attempt.record.author == store.accountID,
                  attempt.coParentID == recipient, pendingCycle(for: child.id) == nil,
                  !store.records.contains(where: { $0.id == attempt.record.id }) else { return nil }
            return plan
        }
    }

    private func retrySharing(_ plan: ScheduleDraft) {
        guard let id = plan.shareAttempt?.record.id else { return }
        let scope = store.calendarDraftScope
        Task {
            await DeviceCustodySharing.shared.send(plan, store: store)
            guard store.calendarDraftScope == scope else { return }
            checkDraft()
            if let attempt = deviceSchedules[plan.childID]?.shareAttempt, attempt.record.id == id {
                shareError = attempt.failure
            }
        }
    }

    @ViewBuilder private var retrySharingActions: some View {
        let failures = failedSubmissions
        if failures.count == 1, let plan = failures.first {
            Button("Retry sharing", systemImage: "arrow.clockwise") { retrySharing(plan) }
                .disabled(!canRetry(plan))
        } else if failures.count > 1 {
            Menu("Retry sharing") {
                ForEach(failures, id: \.childID) { plan in
                    let name = store.children.first { $0.id == plan.childID }?.childPickerName(in: store.children) ?? "Child"
                    Button(name) { retrySharing(plan) }
                        .disabled(!canRetry(plan))
                }
            }.disabled(!store.online)
        }
    }

    private func canRetry(_ plan: ScheduleDraft) -> Bool {
        guard store.online, let id = plan.shareAttempt?.record.id else { return false }
        return !DeviceCustodySharing.shared.active.contains(id)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 4) {
                calendarHeader
                ScrollViewReader { scroll in
                    Group {
                        if browsing.mode == .week { weekTab } else { calendarTab }
                    }
                    .onChange(of: swapDestination, initial: true) { _, target in
                        guard let target else { return }
                        focusSwap(target)
                        if browsing.mode == .month { scroll.scrollTo("calendar-month-grid", anchor: .center) }
                        else { weekSwapDestinationRevision += 1 }
                        swapDestination = nil
                    }
                }
            }
            .background(Color(uiColor: .systemBackground))
            .navigationTitle("Calendar")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: browsing.monthKey, initial: true) {
                if browsing.monthKey == nil { browsing.monthKey = scheduleDay.key(DevelopmentFixture.calendarNow) }
            }
            .refreshCalendarDate($calendarNow, in: scheduleDay.calendar)
            .onChange(of: store.calendarDraftScope) {
                monthTurn = nil
                dayOpen = false
                dayModal = nil
                modal = nil
                checkDraft()
            }
            .onChange(of: store.children.map(\.id), initial: true) { _, newIDs in
                selectChildren(browsing.childScope.intersection(newIDs))
                checkDraft()
            }
            .onChange(of: store.organizerCalendarMembership?.organizerPlans) { checkDraft() }
            .onChange(of: DeviceCustodySharing.shared.revision) { checkDraft() }
        }
        .requestFeedbackSheet(item: $modal, onDismiss: checkDraft) { route in destination(route) }
        .alert("Schedule sharing didn’t finish", isPresented: Binding(get: { shareError != nil }, set: { if !$0 { shareError = nil } })) {
            Button("OK") { shareError = nil }
        } message: { Text(shareError ?? "") }
        .swapSubmissionSheet(isPresented: $dayOpen) { confirmOnCalendar in
            selectedDaySheet(confirmOnCalendar: confirmOnCalendar)
        }
    }

    private func calendarMonth(containing date: Date, day civil: FamilyDay, children: [CustodySetupChild],
                               allChildren: Bool, filter: String) -> CalendarMonth {
        let timeline = self.timeline
        let devices = cycles(for: children)
        return CalendarMonth(containing: date, day: civil, children: children, familyChildren: familyChildren,
                             allChildren: allChildren, records: store.records, filter: filter) { id, date in
            timeline.monthCustody(on: civil.key(date), child: id, device: devices[id])
        }
    }

    private func eventMonth(containing date: Date, children: [FamilyRecord]) -> CalendarMonth {
        calendarMonth(containing: date, day: FamilyDay(zone: store.familyZone), children: children.map(CustodySetupChild.init),
                      allChildren: children.count == store.children.count, filter: "Custody")
    }

    private var calendarTab: some View {
        let civil = day
        let monthDate = browsing.monthKey.flatMap(civil.date) ?? calendarNow
        let children = visibleChildren
        let month = [monthTurn?.earlier.content, monthTurn?.later.content].compactMap { $0 }.first {
            civil.calendar.isDate($0.start, equalTo: monthDate, toGranularity: .month)
        } ?? calendarMonth(containing: monthDate, day: civil, children: children,
                           allChildren: browsing.childScope.isEmpty, filter: browsing.filter)
        let hasCustodySchedule = (children.isEmpty ? [""] : children.map(\.id)).contains {
            store.hasApprovedCustody(for: $0) || localSchedule(for: $0) != nil
        }
        return List {
            CalendarMonthCard(month: month, day: civil, today: calendarNow, parents: calendarParents,
                              selectedDate: selectedDate, showsCustody: showsCustody,
                              moveMonth: { pageMonth(by: $0, from: month) },
                              openDay: { selectAndOpenDay(civil.key($0)) },
                              pageDisplay: .calendar, pageTurn: reduceMotion ? nil : monthTurn,
                              hasCustodySchedule: hasCustodySchedule)
                .id("calendar-month-grid")
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            PendingUpdateSection(kind: "event")
                .padding(.horizontal, 15)
            offlineNotice
                .padding(.horizontal, 15)
        }
        .listStyle(.insetGrouped)
        .contentMargins(.horizontal, 0, for: .scrollContent)
        .contentMargins(.top, 0, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .background(Color(uiColor: .systemBackground))
        .task(id: monthTurn?.id) {
            // Start the clock after SwiftUI has mounted both grids. Building a
            // busy month should not consume frames from the turn itself.
            guard !Task.isCancelled, var turn = monthTurn else { return }
            turn.start()
            monthTurn = turn
            do { try await Task.sleep(for: .seconds(turn.duration)) } catch { return }
            guard monthTurn?.id == turn.id else { return }
            finishMonthTurn(turn)
        }
        .onChange(of: reduceMotion) { if reduceMotion { monthTurn = nil } }
        .onChange(of: scenePhase) { if scenePhase != .active { monthTurn = nil } }
        .onChange(of: browsing.filter) { monthTurn = nil }
        .onDisappear { monthTurn = nil }
    }

    private func monthPage(at date: Date) -> CalendarPageTurn<CalendarMonth>.Page {
        let projection = calendarMonth(containing: date, day: day, children: visibleChildren,
                                       allChildren: browsing.childScope.isEmpty, filter: browsing.filter)
        return .init(start: projection.start, content: projection, selection: nil)
    }

    private func pageMonth(by offset: Int, from displayed: CalendarMonth) {
        let civil = day
        let requested = browsing.monthKey.flatMap(civil.date) ?? displayed.start
        guard let start = civil.calendar.dateInterval(of: .month, for: requested)?.start,
              let next = civil.calendar.date(byAdding: .month, value: offset, to: start) else { return }
        let outgoingSelection = selectedDate
        dayOpen = false
        browsing.monthKey = civil.key(next)
        browsing.selectedDateKey = nil
        guard !reduceMotion, scenePhase == .active else { monthTurn = nil; return }

        if let turn = monthTurn {
            // Keep additional taps in the navigation binding. Reverse this sheet
            // immediately if the requested month crosses back over its fold.
            if (turn.towardLater && next <= turn.earlier.start) ||
                (!turn.towardLater && next >= turn.later.start) {
                monthTurn = .init(reversing: turn)
            }
        } else {
            let source = CalendarPageTurn<CalendarMonth>.Page(start: displayed.start, content: displayed,
                                                             selection: outgoingSelection)
            monthTurn = .init(from: source, to: monthPage(at: next))
        }
    }

    private func finishMonthTurn(_ turn: CalendarPageTurn<CalendarMonth>) {
        let civil = day
        guard let target = browsing.monthKey.flatMap(civil.date),
              !civil.calendar.isDate(turn.landing.start, equalTo: target, toGranularity: .month) else {
            monthTurn = nil
            return
        }
        monthTurn = .init(from: turn.landing, to: monthPage(at: target))
    }

    private var calendarHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                childPicker.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                modePicker
            }
            VStack(alignment: .leading, spacing: 2) {
                childPicker
                modePicker
            }
        }
        .padding(.horizontal, 15)
        .toolbar(removing: systemToolbarTitle)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                CalendarTabTitle()
            }
            .withoutSharedToolbarBackground()
            if #unavailable(iOS 18) {
                ToolbarItem(placement: .principal) {
                    Color.clear.frame(width: 1, height: 1).accessibilityHidden(true)
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Picker("Show", selection: $browsing.filter) {
                        ForEach(["All", "Custody", "School", "Other"], id: \.self) { Text($0) }
                    }
                    Divider()
                    initialScheduleReviewAction
                    if let pendingCycle, pendingCycle.initialRotationReviewID == nil {
                        Button("Review requested schedule", systemImage: "clock") { present(.proposal(pendingCycle.id)) }
                    }
                    retrySharingActions
                    if pendingCycle == nil || hasSavedSchedule {
                        Button(scheduleActionTitle, systemImage: "calendar.badge.clock") { present(.schedule(child: child)) }
                            .accessibilityIdentifier("calendar-edit-schedule")
                    }
                    if !child.isEmpty, selectedDate != nil, current.schedule != nil {
                        if store.coParentID != nil {
                            Button("Request overnight change") { present(.request) }
                                .disabled(!store.online)
                        }
                        if let profile = store.children.first(where: { $0.id == child }),
                           let value = CalendarMirror.shared.custodyEvent(store, day: day, date: selected, child: profile) {
                            let key = "custody/" + child + "/" + day.key(selected)
                            let dateLabel = day.format(selected, style: .dateTime.month(.abbreviated).day())
                            let mirrored = CalendarMirror.shared.eventReference(store, key: key) != nil
                            Button(mirrored ? "View \(dateLabel) in Calendar" : "Add \(dateLabel) to Calendar", systemImage: "calendar") {
                                present(.export(value, key: key))
                            }
                        }
                    }
                    NavigationLink("Calendar sync") { CalendarSyncScreen() }
                } label: { Label("Calendar options", systemImage: "line.3.horizontal.decrease.circle") }
                Button { present(.event(date: FamilyDay(zone: store.familyZone).key(DevelopmentFixture.calendarNow))) } label: {
                    Label("Add event", systemImage: "plus")
                }
            }
        }
    }

    private var systemToolbarTitle: ToolbarDefaultItemKind? {
        if #available(iOS 18, *) { return .title }
        return nil
    }

    @ViewBuilder private var childPicker: some View {
        if !familyChildren.isEmpty {
            CalendarChildPicker(children: familyChildren, selection: Binding(get: { browsing.childScope }, set: selectChildren))
        }
    }

    private var modePicker: some View {
        CalendarModePicker(mode: browsing.mode) { mode in
            guard browsing.mode != mode else { return }
            if mode == .week {
                selectCalendarDate(familyDay.key(weekAnchor))
            }
            browsing.mode = mode
        }
    }

    private var weekToday: Date { familyDay.dateMatching(calendarNow, in: scheduleDay) }
    private var weekAnchor: Date { browsing.weekAnchor(in: familyDay, today: weekToday) }

    private var weekTab: some View {
        let civil = familyDay
        let anchor = weekAnchor
        let today = weekToday
        let children = visibleChildren
        return CalendarWeekPager(date: anchor, day: civil, project: { date in
            CalendarWeek(containing: date, day: civil, children: children, familyChildren: familyChildren,
                         records: store.records, filter: browsing.filter, timeline: timeline, deviceCycles: cycles(for: children))
        }, navigate: { selectCalendarDate(civil.key($0)) }) { week, paging in
            CalendarWeekView(week: week, day: civil, today: today, parents: calendarParents,
                             selectedKey: civil.key(anchor), swapDestinationRevision: weekSwapDestinationRevision,
                             eventToReveal: $browsing.eventToReveal,
                             paging: paging, goToToday: { selectCalendarDate(civil.key(today)) },
                             openDay: selectAndOpenDay,
                             openEvent: { _, occurrence in present(.existingEvent(occurrence)) },
                             openHandoff: { _, transfer in
                                 let stayDate = transfer.isIndependent ? transfer.current.date : transfer.anchor
                                 openDay(stayDate, stayChildID: transfer.childIDs.first)
                             }, notices: { offlineNotice.padding(.horizontal, 15) })
                .onChange(of: browsing.childScope) { paging.cancel() }
                .onChange(of: browsing.filter) { paging.cancel() }
                .onChange(of: weekSwapDestinationRevision) { paging.cancel() }
                .onChange(of: dayOpen || modal != nil) { if dayOpen || modal != nil { paging.cancel() } }
        }
    }

    @ViewBuilder private var offlineNotice: some View {
        if !store.online && store.familyID != nil {
            Text("Offline · showing saved calendar").font(.footnote).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var initialScheduleReviewAction: some View {
        let reviews = store.initialRotationReviews
        if !reviews.isEmpty {
            Button(reviews.count == 1 ? "Review initial schedule" : "Review initial schedules", systemImage: "clock") {
                if reviews.count == 1, let recordID = reviews[0].recordIDs.first {
                    present(.proposal(recordID))
                } else {
                    present(.requestList)
                }
            }
            .accessibilityIdentifier("calendar-initial-review")
        }
    }

    private func selectCalendarDate(_ key: String) {
        monthTurn = nil
        browsing.selectedDateKey = key
        browsing.monthKey = key
    }

    private func selectAndOpenDay(_ key: String) {
        selectCalendarDate(key)
        openDay(key)
    }

    private func openDay(_ dateKey: String, stayChildID: String? = nil) {
        detailDateKey = dateKey
        initialStayChildID = stayChildID
        dayOpen = true
    }

    private func selectChildren(_ ids: Set<String>) {
        guard browsing.childScope != ids else { return }
        monthTurn = nil
        browsing.childScope = ids
        dayOpen = false
        dayModal = nil
        modal = nil
    }

    private func focusSwap(_ target: SwapCalendarDestination) {
        monthTurn = nil
        let familyIDs = Set(store.children.map(\.id))
        let affected = target.childIDs.intersection(familyIDs)
        browsing.childScope = affected == familyIDs && affected.count > 1 ? [] : affected
        if !showsCustody { browsing.filter = "All" }
        browsing.monthKey = target.dateKey
        browsing.selectedDateKey = target.dateKey
        dayModal = nil
        dayOpen = false
        modal = nil
    }

    private var calendarParents: [CalendarMonthParent] { CalendarMonthParent.family(in: store) }

    private var hasSavedSchedule: Bool {
        localSchedule != nil || visibleChildren.contains { hasSchedule(for: $0.id) } ||
            pendingCycle.map { ($0.payload["proposer"] ?? $0.author) == store.accountID } == true
    }

    private var scheduleActionTitle: String { hasSavedSchedule ? "Edit schedule" : "Finish schedule setup" }

    private func selectedDaySheet(confirmOnCalendar: @escaping (AppConfirmation) -> Void) -> some View {
        let civil = day
        let date = detailDate
        let schedule = timeline
        let children = familyChildren
        let visible = visibleChildren
        let devices = cycles(for: visible)
        let assignments: [CalendarDayAssignment]
        if visible.isEmpty {
            assignments = [CalendarDayAssignment(child: nil, custody: schedule.monthCustody(on: civil.key(date), child: "", device: devices[""]), days: civil)]
        } else {
            assignments = visible.map { child in
                let cycle = devices[child.id]
                let custody = schedule.monthCustody(on: civil.key(date), child: child.id, device: cycle)
                return CalendarDayAssignment(child: child, custody: custody, days: cycle?.days ?? civil)
            }
        }
        let combined = childID.isEmpty && children.count > 1
        let dateKey = civil.key(date)
        let previews = schedule.stayPreviews(on: dateKey, children: visible) { devices[$0] }
        func previewForChild(_ child: CustodySetupChild) -> FamilyStayPreview? {
            guard let group = previews.first(where: { preview in
                preview.current.children.contains { $0.id == child.id }
            }) else { return nil }
            if group.current.children.count == 1 { return group }
            // A third child's schedule can enable tabs for siblings who share both stays.
            return schedule.stayPreviews(on: dateKey, children: [child]) { devices[$0] }.first
        }

        return CalendarDayDetails(date: date, day: civil, assignments: assignments, familyChildren: children, combined: combined,
                                  parents: calendarParents, events: events, setupTitle: setupTitle(for:),
                                  presentingEditor: dayModal != nil, close: { dayOpen = false },
                                  onConfirmedRequest: confirmOnCalendar,
                                  openSetup: { id in dayModal = .schedule(child: id, individualSetup: children.count > 1 && !hasSchedule(for: id)) },
                                  addEvent: { dayModal = .event(date: civil.key(date)) },
                                  eventEditor: { occurrence, reportHeight in
                                      CalendarEventEditor(date: occurrence.value.date, children: store.children,
                                                          day: FamilyDay(zone: store.familyZone), today: calendarNow,
                                                          month: eventMonth, occurrence: occurrence,
                                                          closeDetails: { dayOpen = false }, formHeightChanged: reportHeight)
                                  }, previews: previews, previewForSelectedChild: previewForChild,
                                  deviceCycles: devices, initialStayChildID: $initialStayChildID,
                                  pending: ScheduleRequestScope.pending(in: store.records, on: dateKey,
                                                                        children: visible.map(\.id), day: civil))
        .requestFeedbackSheet(item: $dayModal, onDismiss: checkDraft) { route in
            destination(route, confirmOnCalendar: confirmOnCalendar)
        }
    }

    private func present(_ route: CalendarModal) {
        if dayOpen { dayModal = route } else { modal = route }
    }

    @ViewBuilder private func destination(_ route: CalendarModal, confirmOnCalendar: ((AppConfirmation) -> Void)? = nil) -> some View {
        switch route {
        case .schedule(let scheduleChild, let individualSetup):
            let ids = scheduleChild.isEmpty ? browsing.childScope : Set([scheduleChild])
            let allChildren = ids.isEmpty || ids == Set(store.children.map(\.id))
            let resume = allChildren && !individualSetup && !hasSavedSchedule && (hasFamilySetupDraft || store.children.count > 1)
            ScheduleEditor(childIDs: ids.isEmpty ? nil : ids, resumeSetup: resume, onSaved: showSavedSchedule,
                           confirmOnCalendar: confirmOnCalendar)
        case .event(let date):
            CalendarEventEditor(date: date, children: store.children, day: FamilyDay(zone: store.familyZone),
                                today: calendarNow, month: eventMonth)
        case .existingEvent(let occurrence):
            CalendarEventEditor(date: occurrence.value.date, children: store.children, day: FamilyDay(zone: store.familyZone),
                                today: calendarNow, month: eventMonth, occurrence: occurrence)
        case .proposal(let id):
            ProposalDetail(proposalID: id)
        case .requestList:
            CalendarScheduleRequestList()
        case let .export(value, key):
            CalendarExportDestination(value: value, key: key)
        case .request:
            let replacement = (current.incoming ?? current.holder) == store.accountID ? (store.coParentID ?? "") : store.accountID
            ChangeRequestEditor(child: child, start: selected, end: selected, replacement: replacement)
        }
    }

    private func showSavedSchedule(_ plan: ScheduleDraft) {
        monthTurn = nil
        if !childID.isEmpty { browsing.childScope = plan.childID.isEmpty ? [] : [plan.childID] }
        browsing.monthKey = plan.dateKey
        browsing.selectedDateKey = nil
        dayOpen = false
        checkDraft()
    }

    private func checkDraft() {
        hasFamilySetupDraft = CalendarDraftVault.hasCustodySetup(for: store.calendarDraftScope)
        deviceSchedules = (try? store.appliedCalendarSchedules()) ?? [:]
    }

    private func pendingCycle(for id: String) -> FamilyRecord? {
        pending.first { $0.payload["type"] == "cycle" && ScheduleRequestScope.childIDs(in: $0).contains(id) }
    }

    private func hasSchedule(for id: String) -> Bool {
        localSchedule(for: id) != nil || store.hasApprovedCustody(for: id)
    }

    private func setupTitle(for id: String) -> String? {
        guard pendingCycle(for: id) == nil else { return nil }
        if hasSchedule(for: id) { return "Edit schedule" }
        return "Finish schedule setup"
    }
}

struct CalendarModePicker: View {
    @Environment(Appearance.self) private var appearance
    @Environment(\.colorScheme) private var scheme
    let mode: CalendarDisplayMode
    let select: (CalendarDisplayMode) -> Void

    var body: some View {
        let colors = appearance.primaryActionColors(for: scheme, enabled: true, pressed: false)
        HStack(spacing: 0) {
            ForEach(CalendarDisplayMode.allCases, id: \.self) { option in
                let active = mode == option
                Button {
                    select(option)
                } label: {
                    Text(LocalizedStringKey(option.rawValue))
                        .font(.subheadline.weight(.semibold))
                        .fixedSize()
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(minHeight: 44)
                        .foregroundStyle(active ? colors.label : Color.primary)
                        .background {
                            if active { Capsule().fill(colors.fill).padding(.vertical, 5) }
                        }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : [])
                .accessibilityIdentifier("calendar-mode-" + option.rawValue.lowercased())
            }
        }
        .padding(.horizontal, 2)
        .background { Capsule().fill(Color(uiColor: .tertiarySystemFill)).padding(.vertical, 3) }
    }
}

struct CalendarChildPicker: View {
    let children: [CustodySetupChild]
    @Binding var selection: Set<String>
    var includesAllChildren = true
    @Environment(\.dynamicTypeSize) private var typeSize

    private var selected: [CustodySetupChild] { children.filter { selection.contains($0.id) } }

    private func menuName(_ child: CustodySetupChild) -> String {
        child.pickerName(in: children)
    }

    private var picker: some View {
        Picker("Children", selection: $selection) {
            if includesAllChildren {
                Text("All children").tag(Set<String>())
                if selected.count > 1 { Text(selected.map(menuName).formatted(.list(type: .and))).tag(selection) }
            }
            ForEach(children) { child in Text(menuName(child)).tag(Set([child.id])) }
        }
    }

    var body: some View {
        if !includesAllChildren && children.count == 2 && !typeSize.isAccessibilitySize {
            picker.pickerStyle(.segmented)
                .accessibilityIdentifier("calendar-stay-child-picker")
        } else {
            menu
        }
    }

    private var menu: some View {
        let names = selected.map(menuName)
        let name = names.isEmpty ? "All children" : names.formatted(.list(type: .and))
        return Menu {
            picker
        } label: {
            HStack(spacing: 6) {
                Image(systemName: selected.count == 1 ? "person" : "person.2")
                if selected.count > 1 {
                    ViewThatFits(in: .horizontal) {
                        Text(name).fixedSize(horizontal: true, vertical: false)
                        Text("\(selected.count) children")
                    }
                } else {
                    Text(name).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
                Image(systemName: "chevron.down").font(.caption.weight(.semibold))
            }
            .font(.body.weight(.medium))
            .foregroundStyle(.tint)
            .frame(minHeight: 44, alignment: .leading)
            .contentShape(.rect)
        }
        .accessibilityLabel("Children")
        .accessibilityValue(name)
        .accessibilityIdentifier(includesAllChildren ? "calendar-child-picker" : "calendar-stay-child-picker")
    }
}

@MainActor
private struct CalendarTabTitle: View {
    // A new process gets one first visit, including after switching accounts or scenes.
    private static var hasVisited = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var playing = false

    var body: some View {
        HStack(spacing: 6) {
            CalendarHeaderArt(animate: playing && !reduceMotion) { playing = false }
            Text("Calendar")
                .font(.title.bold())
                .accessibilityAddTraits(.isHeader)
        }
        .fixedSize(horizontal: true, vertical: false)
        .task(id: scenePhase) {
            playing = false
            guard scenePhase == .active, !Self.hasVisited else { return }
            Self.hasVisited = true
            playing = !reduceMotion
        }
        .onDisappear { playing = false }
        .onChange(of: reduceMotion) { if reduceMotion { playing = false } }
    }
}
