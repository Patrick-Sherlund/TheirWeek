import SwiftUI

enum CustodySetupSheet: String, Identifiable {
    case children, copy, pattern, start, parent, ownName, handoff, pickup, cycle
    var id: Self { self }
}

extension CustodySetupDraft {
    var previewChildren: [CustodySetupChild] {
        mode == .same ? children : children.filter { $0.id == selectedChildID }
    }

    var scopeTitle: String {
        if children.isEmpty { return "Family schedule" }
        if mode == .separate || children.count == 1 { return childLabel(for: selectedChildID) + "’s schedule" }
        if children.count == 2 {
            return childLabel(for: children[0].id) + " & " + childLabel(for: children[1].id) + "’s schedule"
        }
        return "Schedule for all \(children.count) children"
    }
}

struct CustodySetupScreen: View {
    @Environment(AppStore.self) private var store
    @Environment(Appearance.self) private var appearance
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isOnModalSheet) private var isOnModalSheet
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale
    let onSaved: (ScheduleDraft, CustodySaveNotice?) -> Void
    let onBack: () -> Void
    var onSkip: (() -> Void)? = nil
    var childScope: Set<String>?
    var resumesFamilySetup = false
    var counter: FamilyRecord?

    @State private var draft: CustodySetupDraft?
    @State private var sheet: CustodySetupSheet?
    @State private var saving = false
    @State private var needsDraftWrite = false
    @State private var error: String?
    @State private var calendarNow = DevelopmentFixture.calendarNow

    private var palette: FamilySetupPalette {
        FamilySetupPalette(scheme: scheme, contrast: contrast, isOnModalSheet: isOnModalSheet)
    }
    private var accent: Color { appearance.familySetupAccent(for: scheme) }
    private var parents: [CalendarMonthParent] { CalendarMonthParent.family(in: store) }

    private var isFamilySetup: Bool { onSkip != nil || resumesFamilySetup }
    private var scopedChildren: [CustodySetupChild] {
        store.children.filter { childScope?.contains($0.id) ?? true }.map(CustodySetupChild.init)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(counter == nil ? "Custody schedule" : "Counterproposal")
                        .font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                        .padding(.top, 4).padding(.horizontal, 4)
                    if scopedChildren.isEmpty && (isFamilySetup || !store.children.isEmpty || counter != nil) {
                        Text("Add a child to set up custody.")
                            .foregroundStyle(palette.secondaryInk)
                            .padding(.top, 18).padding(.horizontal, 4)
                    } else if let draft {
                        if isFamilySetup && draft.children.count > 1 {
                            modeSelector(draft).padding(.top, 12)
                        }
                        VStack(alignment: .leading, spacing: 0) { scope(draft) }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 12).id("schedule-scope")
                        settings(draft).padding(.top, 8)
                        firstPickup(draft.activeSchedule)
                        if let approval = approvalCopy(draft) {
                            Text(approval).font(.footnote).foregroundStyle(palette.secondaryInk)
                                .padding(.vertical, 8)
                        }
                        schedulePreview(draft).padding(.top, 6)
                    } else {
                        Button("Retry", action: load).padding(.top, 16)
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                navigation.padding(.horizontal, 16).background(palette.pageColor)
                    .disabled(sheet != nil).accessibilityHidden(sheet != nil)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let draft {
                    action(draft, in: proxy)
                        .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 12)
                        .background(palette.pageColor)
                        .confirmationActionBar()
                }
            }
        }
        .foregroundStyle(palette.ink)
        .background { if !isOnModalSheet { palette.pageColor.ignoresSafeArea() } }
        .tint(accent)
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .modalSheetBackdrop(isActive: onSkip == nil && sheet == nil) {
            if !saving { onBack() }
        }
        .accessibilityHidden(sheet != nil)
        .onChange(of: store.calendarDraftScope, initial: true) { sheet = nil; error = nil; load() }
        .onChange(of: store.children) { reconcileDraft() }
        .onChange(of: store.familyZone.identifier) { reconcileDraft() }
        .sheet(item: $sheet) { destination in
            if destination == .ownName {
                CustodyParentNameSheet(parentID: store.accountID)
            } else if let draft {
                CustodySetupOptions(destination: destination, draft: draft, parents: parents, today: calendarNow,
                                    palette: FamilySetupPalette(scheme: scheme, contrast: contrast, isOnModalSheet: true),
                                    accent: accent, showsAvatars: !isFamilySetup, update: mutate)
            }
        }
        .alert("Custody schedule", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
    }

    private func approvalCopy(_ draft: CustodySetupDraft) -> String? {
        if needsConnection(draft) {
            return "Connect to the co-parent to send these schedule changes for approval."
        }
        guard store.online, store.familyID != nil, let coParent = store.coParentID, !draft.children.isEmpty,
              draft.nextChildID == nil else { return nil }
        let name = store.custodyName(coParent)
        return draft.children.count == 1 ? "\(name) will review the schedule before it becomes shared." :
            "\(name) will review the schedules before they become shared."
    }

    private func hasSharedSchedule(_ draft: CustodySetupDraft) -> Bool {
        let ids = Set(draft.children.map(\.id))
        return store.records.contains { $0.kind == "proposal" && $0.payload["type"] == "cycle" &&
            ["approved", "pending"].contains($0.payload["status"]) && $0.payload["child"].map(ids.contains) == true }
    }

    private func needsConnection(_ draft: CustodySetupDraft) -> Bool {
        guard store.familyID != nil, draft.nextChildID == nil, (!store.online || store.coParentID == nil) else { return false }
        return counter != nil || hasSharedSchedule(draft)
    }

    private func action(_ draft: CustodySetupDraft, in proxy: ScrollViewProxy) -> some View {
        let title = primaryTitle(draft)
        return Button(typeSize.isAccessibilitySize && draft.nextChildID != nil ? "Next child" : title) {
            primaryAction(draft, in: proxy)
        }
        .buttonStyle(PrimaryAction())
        .disabled(!draft.activeSchedule.isValidForSetup || saving || needsConnection(draft))
        .accessibilityLabel(title)
        .accessibilityIdentifier("schedule-primary")
    }

    private var navigation: some View {
        HStack {
            if let onSkip {
                Button { leave(onBack) } label: {
                    Label("Back", systemImage: "chevron.left").labelStyle(.titleAndIcon)
                        .frame(minHeight: 44).contentShape(.rect)
                }
                Spacer(minLength: 8)
                Button { leave(onSkip, resumeLater: true) } label: {
                    Text("Skip for now").frame(minHeight: 44).contentShape(.rect)
                }
            } else {
                Button("Close", action: onBack).frame(minHeight: 44)
                Spacer()
            }
        }
        .buttonStyle(.plain).foregroundStyle(accent).padding(.horizontal, 4)
    }

    private func modeSelector(_ draft: CustodySetupDraft) -> some View {
        let vertical = typeSize.isAccessibilitySize
        return Group {
            if vertical { VStack(spacing: 4) { modeButtons(draft) } }
            else { HStack(spacing: 3) { modeButtons(draft) } }
        }
        .padding(3).background(palette.divider.opacity(0.37), in: .rect(cornerRadius: 13))
    }

    @ViewBuilder private func modeButtons(_ draft: CustodySetupDraft) -> some View {
        modeButton("Same schedule", .same, draft)
        modeButton("Separate schedules", .separate, draft)
    }

    private func modeButton(_ title: String, _ mode: CustodySetupMode, _ draft: CustodySetupDraft) -> some View {
        let selected = draft.mode == mode
        return Button { mutate { $0.switchMode(mode) } } label: {
            Text(title).font(.body.weight(selected ? .semibold : .medium))
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4).padding(.vertical, 5).frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(selected ? (scheme == .dark ? Color.black : .white) : palette.ink)
                .background(selected ? accent : .clear, in: .rect(cornerRadius: 11))
                .contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private func scope(_ draft: CustodySetupDraft) -> some View {
        let children = draft.children
        let selected = draft.childLabel(for: draft.selectedChildID)
        if children.count <= 1 || draft.mode == .same {
            heading(children.count > 2 && childScope != nil ? "Schedule for \(children.count) children" : draft.scopeTitle)
            if children.count > 2 {
                Text(children.map { draft.childLabel(for: $0.id) }.joined(separator: ", "))
                    .foregroundStyle(palette.secondaryInk).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4).padding(.top, 5)
            }
        } else {
            if children.count == 2 {
                let stack = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 8))
                stack {
                    ForEach(children) { child in tile(child, in: draft) }
                }
                heading(draft.scopeTitle).padding(.top, 14)
            } else {
                Button { sheet = .children } label: {
                    CustodySettingRow(title: selected + "’s schedule", value: countText(draft),
                                      valueColor: palette.secondaryInk, titleFont: .headline.bold(), arrow: "chevron.down")
                        .padding(.horizontal, 14)
                }
                .buttonStyle(.plain).custodyCard(palette)
                .accessibilityLabel(selected + "’s schedule").accessibilityValue(countText(draft))
                .accessibilityHint("Choose a child").accessibilityIdentifier("schedule-child-picker")
            }
            if !draft.candidateChildIDsForCopy.isEmpty {
                Button { sheet = .copy } label: {
                    Label("Copy from a sibling", systemImage: "square.on.square")
                        .frame(minHeight: 44).contentShape(.rect)
                }
                .buttonStyle(.plain).foregroundStyle(accent).padding(.horizontal, 5)
            }
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader).padding(.horizontal, 4)
    }

    private func tile(_ child: CustodySetupChild, in draft: CustodySetupDraft) -> some View {
        let selected = child.id == draft.selectedChildID
        let ready = draft.reviewedIDs.contains(child.id)
        let pattern = draft.schedulesByChild[child.id]?.pattern.rawValue ?? ""
        let state = selected ? "Editing" : (ready ? "Ready · " + pattern : "To set up")
        return Button { mutate { $0.selectChild(child.id) } } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(draft.childLabel(for: child.id)).font(.headline.bold())
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if ready && !selected { Image(systemName: "checkmark").accessibilityHidden(true) }
                    Text(state)
                }.font(.subheadline).foregroundStyle(selected ? palette.ink : palette.secondaryInk)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 13).padding(.vertical, 9)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(selected ? accent.opacity(0.09) : palette.cardColor, in: .rect(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(selected ? accent : palette.divider, lineWidth: selected ? 1.4 : 1) }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(draft.childLabel(for: child.id)).accessibilityValue(state)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func countText(_ draft: CustodySetupDraft) -> String { "\(draft.reviewedIDs.count) of \(draft.children.count) ready" }


    private func settings(_ draft: CustodySetupDraft) -> some View {
        let schedule = draft.activeSchedule
        let day = FamilyDay(zone: TimeZone(identifier: schedule.zoneID) ?? store.familyZone)
        let date = day.date(schedule.dateKey)
        let cycle = schedule.cycle(parent: store.accountID, coParent: store.coParentID ?? "co-parent")
        let owner = date.flatMap { cycle.holder(on: $0) }
        let parent = parents.first { $0.id == owner }
        let time = schedule.timed ? date.map { day.clock(day.time(on: $0, minute: schedule.handoffMinute)) } : nil
        let zone = day.calendar.timeZone
        let zoneName = zone.localizedName(for: .generic, locale: locale) ?? zone.identifier
        return VStack(spacing: 0) {
            setting("Pattern", schedule.pattern.rawValue, .pattern, "schedule-pattern")
            Divider()
            setting("Start date", date.map { day.format($0, style: .dateTime.month(.abbreviated).day().year()) } ?? "", .start, "schedule-start-date")
            Divider()
            let needsName = store.needsCustodyName(for: store.accountID)
            setting("First night with", needsName ? "Add parent name" : (parent?.name ?? "Choose parent"),
                    needsName ? .ownName : .parent, "schedule-first-parent",
                    color: parent?.textColor(in: palette), personID: needsName || isFamilySetup ? nil : parent?.id)
            Divider()
            setting("Handoff time", (time ?? "Add time") + " · " + zoneName, .handoff, "schedule-handoff")
        }.padding(.horizontal, 16).custodyCard(palette)
    }

    private func firstPickup(_ schedule: ScheduleDraft) -> some View {
        let day = FamilyDay(zone: TimeZone(identifier: schedule.zoneID) ?? store.familyZone)
        let title: String
        if let minute = schedule.initialPickupMinute, let date = day.date(schedule.dateKey) {
            let details = [day.clock(day.time(on: date, minute: minute)), schedule.initialPickupLocation]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            title = "First-day pickup · " + details
        } else { title = "Add first-day pickup" }
        return Button { sheet = .pickup } label: {
            Text(title).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
        }
        .buttonStyle(.plain).padding(.horizontal, 4).foregroundStyle(accent)
        .accessibilityIdentifier("schedule-initial-pickup")
    }

    private func setting(_ title: String, _ value: String, _ destination: CustodySetupSheet, _ id: String, color: Color? = nil,
                         personID: String? = nil) -> some View {
        Button { sheet = destination } label: {
            CustodySettingRow(title: title, value: value, valueColor: color ?? accent, personID: personID)
        }
        .buttonStyle(.plain).accessibilityLabel(title).accessibilityValue(value).accessibilityIdentifier(id)
    }

    private func schedulePreview(_ draft: CustodySetupDraft) -> some View {
        let cycle = draft.activeSchedule.cycle(parent: store.accountID, coParent: store.coParentID ?? "co-parent")
        let day = cycle.days
        let window = CalendarMonth(rotation: cycle, children: draft.previewChildren)
        let title = Text("Schedule preview").font(.title2.bold()).accessibilityAddTraits(.isHeader)
        let stackedHeader = VStack(alignment: .leading, spacing: 0) {
            title.fixedSize(horizontal: false, vertical: true)
            fullCycleButton
        }
        return VStack(alignment: .leading, spacing: 0) {
            if typeSize.isAccessibilitySize {
                stackedHeader
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        title.fixedSize()
                        Spacer(minLength: 8)
                        fullCycleButton.fixedSize()
                    }
                    stackedHeader
                }
            }
            if let range = window.rotationDateRangeLabel(day: day, locale: locale) {
                Text(range).font(.subheadline).foregroundStyle(palette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("schedule-preview-range")
            }
            CalendarMonthCard(month: window, day: day, today: calendarNow, parents: parents,
                              selectedDate: day.date(cycle.anchor), showsCustody: true, rotation: .preview)
                .padding(.top, 16)
        }
        .refreshCalendarDate($calendarNow, in: day.calendar)
    }

    private var fullCycleButton: some View {
        Button { sheet = .cycle } label: {
            HStack(spacing: 5) {
                Text("Full cycle")
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).accessibilityHidden(true)
            }.frame(minHeight: 44).contentShape(.rect)
        }
        .buttonStyle(.plain).foregroundStyle(accent)
    }

    private func primaryTitle(_ draft: CustodySetupDraft) -> String {
        let count = draft.children.count
        if counter != nil { return "Send counterproposal" }
        if let next = draft.nextChildID { return "Next: " + draft.childLabel(for: next) + "’s schedule" }
        if !isFamilySetup {
            if store.familyID != nil, count > 0 {
                if hasSharedSchedule(draft) { return "Send for approval" }
                if store.online, store.coParentID != nil {
                    return count == 1 || draft.mode == .same ? "Save and share schedule" : "Save and share schedules"
                }
            }
            return draft.mode == .separate && count > 1 ? "Save \(count) schedules" : "Save schedule"
        }
        if count == 1 { return "Save schedule" }
        if draft.mode == .same { return count == 2 ? "Save for both children" : "Save for all \(count) children" }
        return count == 2 ? "Save both schedules" : "Save all \(count) schedules"
    }

    private func primaryAction(_ draft: CustodySetupDraft, in proxy: ScrollViewProxy) {
        guard !saving, draft.activeSchedule.isValidForSetup else { return }
        if store.needsCustodyName(for: store.accountID) {
            sheet = .ownName
            return
        }
        if draft.mode == .separate, draft.nextChildID != nil {
            mutate { $0.reviewAndAdvance() }
            proxy.scrollTo("schedule-scope", anchor: .top)
            if let current = self.draft {
                AccessibilityNotification.Announcement(current.childLabel(for: current.selectedChildID) + "’s schedule").post()
            }
            return
        }
        saving = true
        let scope = store.calendarDraftScope
        Task {
            defer { saving = false }
            do {
                if isFamilySetup { try draft.persist(in: store) }
                let saved: [ScheduleDraft]
                if !isFamilySetup, draft.children.count <= 1 {
                    var plan = draft.activeSchedule
                    plan.childID = draft.selectedChildID
                    saved = [try await store.saveCalendarSchedule(plan, counter: counter)]
                } else {
                    let editedIDs = isFamilySetup ? nil : Set(draft.children.map(\.id))
                    saved = try await store.saveCustodySetup(draft.schedulesForSaving(), editingChildIDs: editedIDs, organizerSetup: isFamilySetup)
                }
                guard store.calendarDraftScope == scope, let first = saved.first else { return }
                let pending = Set(store.records.compactMap { record -> String? in
                    guard record.kind == "proposal", record.payload["type"] == "cycle",
                          record.payload["status"] == "pending", record.payload["proposer"] == store.accountID else { return nil }
                    return record.payload["child"]
                })
                let notice = draft.children.isEmpty ? nil : CustodySaveNotice(
                    draft: draft, plans: saved, scope: scope, pendingChildren: pending, entireFamily: saved.count == store.children.count
                )
                onSaved(saved.first { $0.childID == draft.selectedChildID } ?? first, notice)
            } catch {
                if store.calendarDraftScope == scope { self.error = error.localizedDescription }
            }
        }
    }

    private func load() {
        draft = nil
        needsDraftWrite = false
        guard !scopedChildren.isEmpty || (!isFamilySetup && store.children.isEmpty && childScope == nil && counter == nil) else { return }
        do {
            draft = try CustodySetupDraft.load(in: store, childIDs: childScope, resumeSetup: isFamilySetup, counter: counter)
        }
        catch { self.error = error.localizedDescription }
    }

    private func mutate(_ change: (inout CustodySetupDraft) -> Void) {
        guard var updated = draft, !saving else { return }
        change(&updated)
        guard updated != draft else { return }
        keep(updated)
    }

    private func reconcileDraft() {
        guard var updated = draft, !scopedChildren.isEmpty else {
            sheet = nil
            load()
            return
        }
        updated.reconcile(with: scopedChildren, familyZoneID: store.familyID == nil ? nil : store.familyZone.identifier)
        if updated != draft {
            sheet = nil
            keep(updated)
        }
    }

    private func keep(_ updated: CustodySetupDraft) {
        draft = updated
        if !isFamilySetup, counter == nil, updated.children.count <= 1,
           store.savedCustodySchedule(for: updated.selectedChildID) == nil,
           !store.records.contains(where: { $0.kind == "proposal" && $0.payload["type"] == "cycle" &&
               $0.payload["child"] == updated.selectedChildID && ["pending", "approved"].contains($0.payload["status"]) }) {
            var plan = updated.activeSchedule
            plan.childID = updated.selectedChildID
            do { try CalendarDraftVault.save(plan, for: store.calendarDraftScope) }
            catch { self.error = error.localizedDescription }
        }
        guard isFamilySetup else { return }
        needsDraftWrite = true
        do { try updated.persist(in: store); needsDraftWrite = false }
        catch { self.error = error.localizedDescription }
    }

    private func leave(_ action: () -> Void, resumeLater: Bool = false) {
        guard !saving else { return }
        if needsDraftWrite || resumeLater, let draft {
            do { try draft.persist(in: store); needsDraftWrite = false }
            catch { self.error = error.localizedDescription; return }
        }
        action()
    }
}
