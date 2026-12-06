import SwiftUI

/// A private edit session for one saved revision. Each picker stages its selection until Done.
struct PendingSwapEditFlow: View {
    let original: FamilyRecord
    let savedNights: SwapNights
    let schedule: SwapSchedule
    @Binding var childIDs: [String]
    @Binding var nights: SwapNights
    let connectionProblem: String?
    let saving: Bool
    let saveError: String?
    let close: () -> Void
    let save: () -> Void

    private enum Route: Hashable { case children, nights(String), review }
    @State private var route: Route?
    @State private var expanded = false
    @State private var confirmingDiscard = false
    @Environment(AppStore.self) private var store
    @Environment(\.locale) private var locale

    private var savedChildren: Set<String> { Set(ScheduleRequestScope.childIDs(in: original)) }
    private var changed: Bool { nights != savedNights || Set(childIDs) != savedChildren }
    private var names: String { homeGivenNames(schedule.children.map(\.eventChildName), locale: locale) }
    private var validation: String? {
        guard store.role == "parent", store.accountID == ScheduleRequestScope.senderID(for: original),
              let latest = store.records.first(where: { $0.id == original.id }),
              latest.payload["status"] == "pending", latest.revision == original.revision else {
            return String(localized: "This request has changed. Return to its details to see the current terms.")
        }
        return connectionProblem ?? schedule.childSelectionProblem ?? schedule.firstConflict(in: nights)?.reason
    }
    private var complete: Bool {
        changed && !saving && !nights.taking.isEmpty && !nights.giving.isEmpty && validation == nil
    }
    private var draftRecord: FamilyRecord {
        var draft = original
        draft.payload["child"] = childIDs.first
        draft.payload["childIDs"] = (try? JSONEncoder().encode(childIDs)).map { String(decoding: $0, as: UTF8.self) }
        return draft
    }

    var body: some View {
        SwapEditPage(title: "Edit swap request", back: false, active: route == nil,
                     cancel: cancelEditing, primaryTitle: "Review changes", primaryID: "swap-primary",
                     enabled: complete, primary: { expanded = false; route = .review }) {
            VStack(alignment: .leading, spacing: 0) {
                Button { route = .children } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("Children").font(.body.weight(.medium))
                        Spacer(minLength: 0)
                        Text(names.isEmpty ? String(localized: "Select children") : names)
                            .font(.subheadline).foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                        SwapChevron()
                    }
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    .background(ModalSheetColors.card, in: .rect(cornerRadius: 15))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Children").accessibilityValue(names)
                .accessibilityIdentifier("swap-children")
                Text("Nights to swap").font(.headline).accessibilityAddTraits(.isHeader)
                    .padding(.leading, 8).padding(.top, 16).padding(.bottom, 8)
                summary(editable: true)
                message.padding(.horizontal, 8).padding(.top, 14)
            }
            .padding(.horizontal, 12)
        }
        .alert("Discard changes?", isPresented: $confirmingDiscard) {
            Button("Keep editing", role: .cancel) {}
            Button("Discard changes", role: .destructive, action: close)
        }
        .navigationDestination(item: $route) { destination in
            switch destination {
            case .children:
                CalendarEventChildrenPicker(children: store.children, selected: childIDs,
                                            swapEditCancel: { route = nil }) { selected in
                    childIDs = selected
                }
            case .nights(let parentID):
                if let side = SwapSide.allCases.first(where: { schedule.parent(for: $0)?.id == parentID }) {
                    SwapEditNightPicker(schedule: schedule, side: side, opening: nights,
                                        originatingNight: original.payload["start"].flatMap(schedule.day.date) ?? original.createdAt,
                                        cancel: { route = nil }, apply: { selection in
                        nights[keyPath: side.dates] = selection
                        route = nil
                    })
                }
            case .review:
                review
            }
        }
        .disabled(saving)
    }

    private func cancelEditing() {
        guard !saving else { return }
        if changed { confirmingDiscard = true } else { close() }
    }

    @ViewBuilder private func summary(editable: Bool) -> some View {
        if let requester = schedule.parent(for: .returnNights), let reviewer = schedule.parent(for: .cover) {
            PendingSwapCalendarCard(record: draftRecord, plan: SwapReviewPlan(schedule: schedule, nights: nights),
                                    requester: requester, reviewer: reviewer, day: schedule.day,
                                    expanded: $expanded, editNights: editable ? { route = .nights($0) } : nil)
        }
    }

    @ViewBuilder private var message: some View {
        if let issue = validation ?? saveError {
            Text(issue).font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("swap-validation")
        } else {
            Text("The schedule changes when \(schedule.otherName) accepts.")
                .font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var review: some View {
        SwapEditPage(title: "Review changes", back: true, cancel: { if !saving { route = nil } },
                     primaryTitle: "Save changes", primaryID: "swap-primary", enabled: complete, primary: save) {
            VStack(alignment: .leading, spacing: 12) {
                Text("For \(names)").font(.body.weight(.medium))
                    .padding(.leading, 8)
                changeSummary
                summary(editable: false)
                message.padding(.horizontal, 8)
            }
            .padding(.horizontal, 12)
        }
        .disabled(saving)
    }

    private var changeSummary: some View {
        let removed = savedNights.taking.union(savedNights.giving).subtracting(nights.taking.union(nights.giving)).sorted()
        let additions = nights.taking.subtracting(savedNights.taking).union(nights.giving.subtracting(savedNights.giving)).sorted()
        return VStack(alignment: .leading, spacing: 12) {
            if Set(childIDs) != savedChildren {
                changeGroup("Children changed", lines: childChanges)
            }
            if !removed.isEmpty {
                changeGroup("Removed from swap", lines: removed.flatMap(removedLines))
            }
            if !additions.isEmpty {
                changeGroup("Added to swap", lines: additions.compactMap { key in
                    guard let date = schedule.day.date(key),
                          let parent = schedule.parent(for: nights.taking.contains(key) ? .returnNights : .cover) else { return nil }
                    return String(localized: "\(parent.name) gets \(changeDate(date)).")
                })
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ModalSheetColors.card, in: .rect(cornerRadius: 15))
    }

    @ViewBuilder private func changeGroup(_ title: LocalizedStringKey, lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.footnote).foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line).font(.subheadline)
            }
        }
    }

    private var childChanges: [String] {
        let originalNames = ScheduleRequestScope.givenNames(for: original, roster: store.children.map(CustodySetupChild.init))
        let removed = ScheduleRequestScope.childIDs(in: original).filter { !childIDs.contains($0) }.compactMap { originalNames.byID[$0] }
        let added = schedule.children.filter { !savedChildren.contains($0.id) }.map(\.eventChildName)
        return [
            removed.isEmpty ? nil : String(localized: "Removed: \(homeGivenNames(removed, locale: locale))."),
            added.isEmpty ? nil : String(localized: "Added: \(homeGivenNames(added, locale: locale)).")
        ].compactMap { $0 }
    }

    private func removedLines(_ key: String) -> [String] {
        guard let date = schedule.day.date(key) else { return [] }
        // A removed night belonged to the saved children. A simultaneous child edit
        // must not add a newly selected sibling to that night's before/after summary.
        let originalIDs = ScheduleRequestScope.childIDs(in: original)
        let roster = store.children.filter { originalIDs.contains($0.id) }.map(\.id)
        let names = ScheduleRequestScope.givenNames(for: original, roster: store.children.map(CustodySetupChild.init)).byID
        var groups: [(parent: CalendarMonthParent?, names: [String])] = []
        for id in roster + originalIDs.filter({ !roster.contains($0) }) {
            let owner = schedule.timeline.monthCustody(on: key, child: id, device: schedule.cycles[id]).overnightOwner
            let parent = schedule.parents.first { $0.id == owner || $0.caregiverID == owner }
            if let index = groups.firstIndex(where: { $0.parent?.id == parent?.id }) {
                if let name = names[id] { groups[index].names.append(name) }
            } else {
                groups.append((parent, names[id].map { [$0] } ?? []))
            }
        }
        return groups.map { group in
            let prefix = groups.count > 1 ? homeGivenNames(group.names, locale: locale) + " · " : ""
            if let parent = group.parent {
                return prefix + String(localized: "\(changeDate(date)) stays with \(parent.name).")
            }
            return prefix + String(localized: "\(changeDate(date)) remains unassigned.")
        }
    }

    private func changeDate(_ date: Date) -> String {
        let keys = savedNights.taking.union(savedNights.giving).union(nights.taking).union(nights.giving)
        let years = Set(keys.map { $0.prefix(4) })
        let style = Date.FormatStyle.dateTime.weekday(.abbreviated).month(.abbreviated).day()
        return schedule.day.format(date, style: (years.count > 1 ? style.year() : style).locale(locale))
    }
}

/// Measures the scrolling fields and the fixed action independently of the current detent.
struct SwapEditPage<Fields: View>: View {
    let title: LocalizedStringKey
    let back: Bool
    var active = true
    var footerSpace: CGFloat = 52
    let cancel: () -> Void
    let primaryTitle: LocalizedStringKey
    let primaryID: String
    let enabled: Bool
    let primary: () -> Void
    @ViewBuilder let fields: () -> Fields

    @Environment(\.pendingSwapSheetHeight) private var reportHeight
    @State private var contentHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0
    @State private var navHeight: CGFloat = 54
    private var fittedHeight: CGFloat { contentHeight + footerHeight + navHeight }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                fields().frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4).padding(.bottom, footerSpace)
                    .onCalendarSheetHeightChange { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .accessibilityIdentifier("swap-edit-scroll")
            Button(primaryTitle, action: primary)
                .buttonStyle(PrimaryAction(.request)).disabled(!enabled)
                .accessibilityIdentifier(primaryID)
                .padding(.horizontal, 20).padding(.bottom, 9)
                .onCalendarSheetHeightChange { footerHeight = $0 }
                .confirmationActionBar()
        }
        .onGeometryChange(for: CGFloat.self) { ceil($0.safeAreaInsets.top) } action: { inset in
            if inset > 0 { navHeight = inset }
        }
        .onChange(of: fittedHeight, initial: true) { _, _ in fit() }
        .onChange(of: active) { _, _ in fit() }
        .onAppear { fit() }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden()
        .toolbar {
            if active {
                ToolbarItem(placement: .topBarLeading) {
                    if back {
                        CalendarSheetBackButton("Edit", action: cancel)
                            .accessibilityIdentifier("swap-edit-back")
                    } else {
                        Button("Cancel", action: cancel)
                            .accessibilityIdentifier("swap-edit-cancel")
                    }
                }.withoutSharedToolbarBackground()
            }
        }
        .interactiveDismissDisabled()
        .modalSheetBackdrop(isActive: active, handleDismissAttempt: true, onDismiss: cancel)
        .modalSheetPage()
    }

    private func fit() {
        if active && contentHeight > 0 && footerHeight > 0 { reportHeight(fittedHeight) }
    }
}
