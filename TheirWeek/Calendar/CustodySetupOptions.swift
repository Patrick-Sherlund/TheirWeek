import SwiftUI

struct CustodySetupOptions: View {
    let destination: CustodySetupSheet
    let draft: CustodySetupDraft
    let parents: [CalendarMonthParent]
    let today: Date
    let palette: FamilySetupPalette
    let accent: Color
    let showsAvatars: Bool
    let update: ((inout CustodySetupDraft) -> Void) -> Void

    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale
    @State private var staged: ScheduleDraft?
    @State private var browsedMonth: Date?
    @State private var namingCoParent = false
    @State private var headerHeight: CGFloat = 0
    @State private var contentHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0

    private var schedule: ScheduleDraft { staged ?? draft.activeSchedule }
    private var cycle: CustodyCycle { schedule.cycle(parent: store.accountID, coParent: store.coParentID ?? "co-parent") }
    private var day: FamilyDay { FamilyDay(zone: TimeZone(identifier: schedule.zoneID) ?? .current) }
    private var anchor: Date { day.date(schedule.dateKey) ?? .now }
    private var parentA: CalendarMonthParent? { parents.first(where: \.isSelf) }
    private var parentB: CalendarMonthParent? { parents.first { !$0.isSelf } }
    private var editingCustom: Bool { destination == .pattern && staged?.pattern == .custom }

    private var title: String {
        switch destination {
        case .children: "Choose a child"
        case .copy: "Copy from a sibling"
        case .pattern: editingCustom ? "Custom pattern" : "Choose a pattern"
        case .start: "Start date"
        case .parent: "Who has the first night?"
        case .handoff: "Handoff time"
        case .pickup: "First-day pickup"
        case .cycle: "Full cycle"
        case .ownName: "Add parent name"
        }
    }

    private var subtitle: String {
        if destination == .children { return "\(draft.reviewedIDs.count) of \(draft.children.count) ready" }
        let ids = draft.mode == .separate ? [draft.selectedChildID] : draft.children.map(\.id)
        let names = ids.map(draft.childLabel(for:))
        let children = names.count == 2 ? names.joined(separator: " & ") : names.formatted(.list(type: .and).locale(locale))
        if destination == .parent || destination == .pickup {
            let date = day.format(anchor, style: .dateTime.weekday(.abbreviated).month(.abbreviated).day().locale(locale))
            return children.isEmpty ? date : date + " · " + children
        }
        return names.count > 2 ? "For " + children : draft.scopeTitle
    }

    private var needsDone: Bool {
        destination == .start || destination == .handoff || destination == .pickup || editingCustom ||
            (destination == .parent && schedule.pattern == .twoTwoFiveFive)
    }

    private var pinsHeader: Bool { destination == .start || destination == .cycle }
    private var headerSurface: Color { destination == .cycle ? Color(uiColor: .systemBackground) : palette.pageColor }

    private var detents: Set<PresentationDetent> {
        if destination == .start || editingCustom || (typeSize.isAccessibilitySize && destination != .parent) {
            return [.large]
        }
        if contentHeight == 0 || (pinsHeader && headerHeight == 0) { return [.medium] }
        return [.height(contentHeight + (pinsHeader ? headerHeight : 0) + (needsDone ? footerHeight : 0)), .large]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !pinsHeader { header }
                Text(subtitle).font(.subheadline).foregroundStyle(palette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18).padding(.top, pinsHeader ? 12 : 18).padding(.bottom, 18)
            .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { contentHeight = $0 }
        }
        .accessibilityIdentifier("schedule-options-content")
        .scrollBounceBehavior(.basedOnSize)
        .presentationContentInteraction(.scrolls)
        .safeAreaInset(edge: .top, spacing: 0) {
            if pinsHeader {
                header.padding(.horizontal, 18).padding(.top, 18).background(headerSurface)
                    .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { headerHeight = $0 }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if needsDone {
                Button("Done", action: finish).buttonStyle(PrimaryAction())
                    .padding(.horizontal, 18).padding(.vertical, 8).background(palette.pageColor)
                    .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { footerHeight = $0 }
                    .confirmationActionBar()
            }
        }
        .background {
            if destination == .cycle { headerSurface.ignoresSafeArea() }
        }
        .presentationDetents(detents)
        .modalSheetBackdrop { dismiss() }
        .presentationDragIndicator(.visible)
        .modalSheetSurface()
        .foregroundStyle(palette.ink).tint(accent)
        .environment(\.timeZone, day.calendar.timeZone)
        .sheet(isPresented: $namingCoParent) {
            CustodyParentNameSheet(parentID: store.coParentID ?? "co-parent")
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            sheetHeading.accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.title3.weight(.medium))
                    .frame(width: 44, height: 44).contentShape(.rect)
            }
            .buttonStyle(.plain).foregroundStyle(accent).accessibilityLabel("Close")
            .accessibilityIdentifier("schedule-options-close")
        }
    }

    @ViewBuilder private var sheetHeading: some View {
        if destination == .parent && !typeSize.isAccessibilitySize {
            ViewThatFits(in: .horizontal) {
                Text(title).font(.title.bold()).fixedSize()
                Text(title).font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Text(title).font(.title.bold()).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var content: some View {
        switch destination {
        case .children, .copy:
            children
        case .pattern:
            if editingCustom {
                customBlocks
            } else {
                VStack(spacing: 0) {
                    ForEach(CustodyPattern.allCases) { pattern in
                        if pattern != CustodyPattern.allCases.first { Divider().padding(.horizontal, 14) }
                        patternChoice(pattern)
                    }
                }.custodyCard(palette)
            }
        case .start, .cycle:
            rotationMonth
        case .handoff:
            VStack(alignment: .leading, spacing: 6) {
                Toggle("Recurring handoff", isOn: Binding(get: { schedule.timed }, set: { value in stage { $0.timed = value } }))
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("schedule-recurring-enabled")
                if schedule.timed {
                    timePicker("Handoff time", minute: schedule.handoffMinute, id: "schedule-recurring-time") { minute in
                        stage { $0.handoffMinute = minute }
                    }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 6).custodyCard(palette)
            timeZoneLabel
        case .pickup:
            VStack(alignment: .leading, spacing: 12) {
                timePicker("Pickup time", minute: schedule.initialPickupMinute ?? schedule.handoffMinute, id: "schedule-pickup-time") { minute in
                    stage { $0.initialPickupMinute = minute }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Location (optional)").font(.subheadline.weight(.medium))
                    TextField("Location", text: Binding(
                        get: { schedule.initialPickupLocation ?? "" },
                        set: { value in stage { $0.initialPickupLocation = value } }
                    ))
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 12).frame(minHeight: 44)
                    .custodyCard(palette)
                    .accessibilityLabel("Pickup location (optional)").accessibilityIdentifier("schedule-pickup-location")
                }
                timeZoneLabel
                if draft.activeSchedule.initialPickupMinute != nil {
                    Button("Remove pickup", role: .destructive) {
                        change { $0.initialPickupMinute = nil; $0.initialPickupLocation = nil }
                        dismiss()
                    }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("schedule-remove-pickup")
                }
            }
        case .parent:
            let startsWithSelf = schedule.pattern == .custom ? schedule.blocks.first?.firstParent ?? true : schedule.startsWithA
            parentChoices(selected: startsWithSelf, id: "first") { isSelf in
                if schedule.pattern == .twoTwoFiveFive {
                    stage { $0.setFirstParent(isSelf: isSelf) }
                } else {
                    change { $0.setFirstParent(isSelf: isSelf) }
                    dismiss()
                }
            }
            if schedule.pattern == .twoTwoFiveFive {
                let weekday = (day.calendar.component(.weekday, from: anchor) + 5) % 7
                let friday = day.adding(4 - weekday, to: anchor)
                let label = weekday >= 4 ? "Monday–Tuesday parent" : "Weekend of " + day.format(friday, style: .dateTime.month(.abbreviated).day())
                Text(label).font(.headline).accessibilityAddTraits(.isHeader)
                parentChoices(selected: schedule.alternateChoiceA, id: "alternate") { value in
                    stage { $0.alternateChoiceA = value }
                }
            }
            if store.needsCustodyName(for: "co-parent") {
                Button("Add co-parent name") { namingCoParent = true }
                    .frame(minHeight: 44).accessibilityIdentifier("schedule-add-coparent-name")
            }
        case .ownName:
            EmptyView() // The editor presents the name form directly.
        }
    }

    private var rotationMonth: some View {
        let month = CalendarMonth(rotation: cycle, children: draft.previewChildren,
                                  monthContaining: browsedMonth ?? anchor)
        let picksStart = destination == .start
        return CalendarMonthCard(month: month, day: day, today: today, parents: parents,
                                 selectedDate: picksStart ? anchor : nil, showsCustody: true, moveMonth: { offset in
            browsedMonth = day.calendar.date(byAdding: .month, value: offset, to: month.start)
        }, openDay: picksStart ? selectStartDate : nil, rotation: picksStart ? .startDate : .fullCycle)
    }

    private func selectStartDate(_ date: Date) {
        // Going back to the original anchor also restores a legacy rotation's saved phase.
        var candidate = draft.activeSchedule
        let key = day.key(date)
        if key != candidate.dateKey {
            candidate.dateKey = key
            if candidate.pattern == .twoTwoThree { candidate.startsAtFirstBlock = true }
        }
        staged = candidate
    }

    private var timeZoneLabel: some View {
        LabeledContent("Time zone", value: day.calendar.timeZone.identifier)
            .font(.subheadline).foregroundStyle(palette.secondaryInk)
    }

    private var children: some View {
        let copy = destination == .copy
        let ids = copy ? draft.candidateChildIDsForCopy : draft.children.map(\.id)
        return VStack(spacing: 0) {
            ForEach(ids, id: \.self) { id in
                if id != ids.first { Divider().padding(.horizontal, 12) }
                let current = !copy && id == draft.selectedChildID
                let ready = draft.reviewedIDs.contains(id)
                let pattern = draft.schedulesByChild[id]?.pattern.rawValue ?? ""
                let status = current ? "Editing" : (ready ? "Ready" : "To set up")
                Button {
                    update {
                        if copy { $0.copyFromSibling(id) } else { $0.selectChild(id) }
                    }
                    dismiss()
                } label: {
                    let arrangement = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 9))
                    arrangement {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(draft.childLabel(for: id)).font(.headline)
                            if copy || (ready && !current) { Text(pattern).font(.subheadline).foregroundStyle(palette.secondaryInk) }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        if !copy {
                            HStack(spacing: 4) {
                                if ready && !current { Image(systemName: "checkmark").accessibilityHidden(true) }
                                Text(status)
                            }.font(.subheadline).foregroundStyle(palette.secondaryInk)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(current ? accent.opacity(0.10) : .clear, in: .rect(cornerRadius: 12))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(draft.childLabel(for: id))
                .accessibilityValue(copy ? pattern : (ready && !current ? status + ", " + pattern : status))
                .accessibilityAddTraits(current ? .isSelected : [])
            }
        }
        .custodyCard(palette)
    }

    private func patternChoice(_ pattern: CustodyPattern) -> some View {
        let description: String = switch pattern {
        case .twoTwoThree: "Two nights each, then three with the first parent. The order reverses the next week."
        case .weekly: "Seven nights with each parent, alternating."
        case .twoTwoFiveFive: "Two nights each, then five nights each."
        case .custom: "Set a repeating schedule for each parent."
        }
        return choice(selected: schedule.pattern == pattern) {
            VStack(alignment: .leading, spacing: 3) {
                Text(pattern.rawValue).font(.headline.bold())
                Text(description).font(.subheadline).foregroundStyle(palette.secondaryInk)
            }
        } action: {
            if pattern == .custom {
                stage {
                    if $0.pattern != .custom, $0.blocks.first?.firstParent != $0.startsWithA {
                        for index in $0.blocks.indices { $0.blocks[index].firstParent.toggle() }
                    }
                    $0.pattern = .custom
                }
            } else {
                change { $0.pattern = pattern }
                dismiss()
            }
        }
        .accessibilityLabel(pattern.rawValue).accessibilityValue(description)
    }

    private func choice<Label: View>(selected: Bool, @ViewBuilder label: () -> Label, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                label().fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if selected { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(accent).accessibilityHidden(true) }
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 44).contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func parentChoices(selected: Bool, id: String, choose: @escaping (Bool) -> Void) -> some View {
        VStack(spacing: 0) {
            if let parentA { parentChoice(parentA, selected: selected, id: id) { choose(true) } }
            Divider().padding(.horizontal, 14)
            if let parentB { parentChoice(parentB, selected: !selected, id: id) { choose(false) } }
        }.custodyCard(palette)
    }

    private func parentChoice(_ parent: CalendarMonthParent, selected: Bool, id: String, action: @escaping () -> Void) -> some View {
        choice(selected: selected) {
            let label = Text(parent.pickerName(in: parents, store: store)).font(.body.weight(.medium))
            if showsAvatars {
                CaregiverAvatarRow(personID: parent.id, name: parent.name) { label }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Circle().fill(CalendarMonthParent.color(scheme: palette.scheme, sage: parent.isSage, swatch: true))
                        .frame(width: 14, height: 14)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                        .accessibilityHidden(true)
                    label
                }
            }
        } action: { action() }
        .accessibilityIdentifier("schedule-" + id + (parent.isSelf ? "-self" : "-other"))
    }

    private var customBlocks: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Repeating blocks").font(.headline).accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                ForEach(Array(schedule.blocks.enumerated()), id: \.offset) { index, block in
                    if index > 0 { Divider() }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            let selected = block.firstParent ? parentA : parentB
                            let name = selected?.pickerName(in: parents, store: store) ?? (block.firstParent ? "Parent" : "Co-parent")
                            Group {
                                if showsAvatars {
                                    CaregiverPickerMenu(title: "Parent for block \(index + 1)", selection: Binding(
                                        get: { block.firstParent },
                                        set: { newValue in editBlock(at: index) { $0.firstParent = newValue } }
                                    ), options: [
                                        CaregiverPickerOption(value: true, name: parentA?.name ?? "Parent", personID: parentA?.id),
                                        CaregiverPickerOption(value: false, name: parentB?.name ?? "Co-parent", personID: parentB?.id)
                                    ]) {
                                        CaregiverAvatarRow(personID: selected?.id, name: name) {
                                            HStack(spacing: 5) {
                                                Text(name)
                                                Image(systemName: "chevron.up.chevron.down").font(.footnote).accessibilityHidden(true)
                                            }
                                        }.frame(minHeight: 44)
                                    }
                                } else {
                                    Menu {
                                        Button(parentA?.pickerName(in: parents, store: store) ?? "Parent") { editBlock(at: index) { $0.firstParent = true } }
                                        Button(parentB?.pickerName(in: parents, store: store) ?? "Co-parent") { editBlock(at: index) { $0.firstParent = false } }
                                    } label: {
                                        Label(name, systemImage: "chevron.up.chevron.down").frame(minHeight: 44)
                                    }
                                }
                            }
                            .accessibilityLabel("Parent for block \(index + 1)")
                            .accessibilityValue(name)
                            Spacer()
                            if schedule.blocks.count > 1 {
                                Button {
                                    stage { $0.blocks.remove(at: index) }
                                } label: {
                                    Image(systemName: "minus.circle").frame(width: 44, height: 44)
                                }.accessibilityLabel("Remove block \(index + 1)")
                            }
                        }
                        Stepper(value: Binding(get: { block.days }, set: { value in editBlock(at: index) { $0.days = value } }), in: 1...28) {
                            Text("^[\(block.days) night](inflect: true)")
                        }.accessibilityLabel("Days in block \(index + 1)").accessibilityValue("\(block.days)")
                        .accessibilityIdentifier("custody-block-\(index + 1)-days")
                    }.padding(.vertical, 4)
                }
                if schedule.blocks.count < 14 {
                    Divider()
                    Button("Add block") { stage { $0.blocks.append(CustodyBlock(firstParent: !($0.blocks.last?.firstParent ?? false), days: 2)) } }
                        .frame(minHeight: 44)
                }
            }.padding(.horizontal, 14).custodyCard(palette)
        }
    }

    private func editBlock(at index: Int, _ edit: (inout CustodyBlock) -> Void) {
        stage {
            guard $0.blocks.indices.contains(index) else { return }
            edit(&$0.blocks[index])
        }
    }

    private func change(_ action: (inout ScheduleDraft) -> Void) {
        update {
            var schedule = $0.activeSchedule
            action(&schedule)
            $0.updateActive(schedule)
        }
    }

    private func stage(_ edit: (inout ScheduleDraft) -> Void) {
        var value = schedule
        edit(&value)
        staged = value
    }

    private func timePicker(_ title: String, minute: Int, id: String, set: @escaping (Int) -> Void) -> some View {
        DatePicker(title, selection: Binding(get: { day.time(on: anchor, minute: minute) }, set: { picked in
            set(day.calendar.component(.hour, from: picked) * 60 + day.calendar.component(.minute, from: picked))
        }), displayedComponents: .hourAndMinute)
        .datePickerStyle(.compact)
        .accessibilityIdentifier(id)
    }

    private func finish() {
        switch destination {
        case .start:
            if let staged, staged.dateKey != draft.activeSchedule.dateKey {
                change {
                    $0.dateKey = staged.dateKey
                    $0.startsAtFirstBlock = staged.startsAtFirstBlock
                }
            }
        case .handoff:
            change { $0.timed = schedule.timed; $0.handoffMinute = schedule.handoffMinute }
        case .pickup:
            change {
                $0.initialPickupMinute = schedule.initialPickupMinute ?? schedule.handoffMinute
                let location = schedule.initialPickupLocation?.trimmed
                $0.initialPickupLocation = location?.isEmpty == false ? location : nil
            }
        case .pattern where editingCustom:
            change {
                $0.pattern = .custom
                $0.blocks = schedule.blocks
                $0.startsWithA = schedule.blocks.first?.firstParent ?? schedule.startsWithA
            }
        case .parent where schedule.pattern == .twoTwoFiveFive:
            change { $0.startsWithA = schedule.startsWithA; $0.alternateChoiceA = schedule.alternateChoiceA }
        default: break
        }
        dismiss()
    }
}
