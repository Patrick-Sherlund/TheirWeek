import SwiftUI

struct CalendarEventEditor: View {
    private enum Field { case title, location }
    private typealias Endpoint = EventDateSelection.Endpoint
    private enum PickerSheet: Hashable, Identifiable {
        case children
        case adults
        case dates(Endpoint)
        case time(Endpoint)
        var id: Self { self }
    }

    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var displayCalendar
    @FocusState private var focused: Field?
    @State private var value: CalendarEventValue
    @State private var pickerSheet: PickerSheet?
    @State private var stagedDates: ClosedRange<Date>?
    @State private var initialFocusApplied = false
    @State private var moreOptionsExpanded = false
    @State private var scope: EventScope = .one
    @State private var saving = false
    @State private var newEvent = FamilyRecord(kind: "event", payload: [:])
    @State private var removePrompt = false
    @State private var errorText: String?

    let day: FamilyDay
    let today: Date
    let month: (Date, [FamilyRecord]) -> CalendarMonth
    let occurrence: CalendarOccurrence?
    private let backTitle: LocalizedStringKey
    private let closeDetails: (() -> Void)?
    private let formHeightChanged: ((CGFloat) -> Void)?
    @State private var fieldsHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0
    @State private var navigationHeight: CGFloat = 0

    private var measuredHeight: CGFloat? {
        guard fieldsHeight > 0, footerHeight > 0, navigationHeight > 0 else { return nil }
        // A fixed presentation detent adds the device's bottom safe area.
        return fieldsHeight + footerHeight + navigationHeight
    }

    init(date: String, children: [FamilyRecord], day: FamilyDay, today: Date,
         month: @escaping (Date, [FamilyRecord]) -> CalendarMonth, occurrence: CalendarOccurrence? = nil,
         backTitle: LocalizedStringKey = "Day", closeDetails: (() -> Void)? = nil,
         formHeightChanged: ((CGFloat) -> Void)? = nil) {
        self.day = day
        self.today = today
        self.month = month
        self.occurrence = occurrence
        self.backTitle = backTitle
        self.closeDetails = closeDetails
        self.formHeightChanged = formHeightChanged
        var draft = occurrence?.value ?? CalendarEventValue(date: date)
        if occurrence == nil {
            draft.allDay = false
            draft.childIDs = children.map(\.id)
        }
        Self.normalizeMidnightEnd(in: &draft, day: day)
        _value = State(initialValue: draft)
    }

    private static func normalizeMidnightEnd(in value: inout CalendarEventValue, day: FamilyDay) {
        guard !value.allDay, value.endMinute == 1440, let start = day.date(value.date) else { return }
        value.endDate = day.key(value.endingInstant(starting: start, day: day))
        value.endMinute = 0
    }

    private var children: [FamilyRecord] { store.children }
    private var selectedChildren: [FamilyRecord] {
        guard let assigned = value.childIDs else { return children } // Legacy family-wide event.
        let ids = Set(assigned)
        return children.filter { ids.contains($0.id) }
    }
    private var recurring: Bool {
        guard let record = occurrence?.record else { return false }
        return record.payload["repeat"] == "weekly" || record.payload.keys.contains { $0.hasPrefix("after.") }
    }
    private var canSave: Bool {
        !value.title.trimmed.isEmpty && value.hasValidDates(in: day) && !selectedChildren.isEmpty
    }
    private var adults: [(id: String, name: String)] {
        if !store.signedIn { return [(store.accountID, store.custodyName(store.accountID))] }
        var members = store.members.filter { $0.familyID == store.familyID && ["parent", "viewer", "contributor"].contains($0.role) }
        if let organizer = store.organizerCalendarMembership?.calendarOrganizer,
           let index = members.firstIndex(where: { $0.id == organizer }) {
            let parent = members.remove(at: index)
            members.insert(parent, at: 0)
        }
        return members.map { member in
            (member.id, store.caregiverDisplayName(for: member.id) ?? member.displayName)
        }
    }

    var body: some View {
        Group {
            if closeDetails != nil {
                form
            } else {
                let fitted = measuredHeight.map(PresentationDetent.height) ?? .medium
                NavigationStack { form }
                    .presentationDetents([fitted], selection: .constant(fitted))
                    .presentationContentInteraction(.scrolls)
                    .presentationDragIndicator(.visible)
                    .modalSheetSurface()
            }
        }
        .accessibilityHidden(pickerSheet != nil)
        .interactiveDismissDisabled(saving)
        .modalSheetBackdrop(isActive: pickerSheet == nil, onDismiss: closeEditor)
        .sheet(item: $pickerSheet, onDismiss: applyStagedDates) { picker in
            switch picker {
            case .children:
                CalendarEventChildrenPicker(children: children, selected: selectedChildren.map(\.id)) { selection in
                    if selection != selectedChildren.map(\.id) { value.childIDs = selection }
                }
            case .adults:
                CalendarEventAdultsPicker(options: adultOptions, selected: selectedAdultOptions.map(\.value)) { selection in
                    guard selection != selectedAdultOptions.map(\.value) else { return }
                    let ids = selection.compactMap { $0 }
                    value.setResponsibleAdults(ids, singleName: ids.count == 1 ? adultName(for: ids[0]) : nil)
                }
            case .dates(let endpoint):
                let start = day.date(value.date) ?? day.calendar.startOfDay(for: .now)
                let end = value.endDate.flatMap(day.date) ?? start
                CalendarEventDatesPicker(start: start, end: end, active: endpoint, allDay: value.allDay,
                                         day: day, parents: CalendarMonthParent.family(in: store),
                                         showsCustody: !selectedChildren.isEmpty,
                                         month: { month($0, selectedChildren) },
                                         stage: { stagedDates = $0 }, apply: applyStagedDates)
            case .time(let endpoint):
                CalendarEventTimePicker(title: endpoint == .start ? "Start time" : "End time",
                                        date: endpointDate(endpoint), day: day, minute: endpointMinute(endpoint)) { minute in
                    if endpoint == .start { value.minute = minute } else { value.endMinute = minute }
                }
            }
        }
        .onAppear {
            if !initialFocusApplied {
                initialFocusApplied = true
                if occurrence == nil { focused = .title }
            }
        }
    }

    // Done consumes the range before closing. A completed passive dismissal consumes it here.
    private func applyStagedDates() {
        guard let range = stagedDates else { return }
        stagedDates = nil
        value.date = day.key(range.lowerBound)
        value.endDate = range.lowerBound == range.upperBound ? nil : day.key(range.upperBound)
    }

    private func closeEditor() {
        guard !saving else { return }
        if let closeDetails { closeDetails() } else { dismiss() }
    }

    private var form: some View {
        ScrollViewReader { scroll in
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        titleAndTimingFields
                        fieldGroup {
                            childrenRow
                            Divider()
                            locationRow.id(Field.location)
                            Divider()
                            adultRow
                        }
                        if children.isEmpty {
                            Text("Add a child in Settings to save an event.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        if let occurrence { editOptions(for: occurrence) }
                        if store.signedIn && !store.online {
                            Text("Changes will sync when the connection returns.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .onCalendarSheetHeightChange { fieldsHeight = $0 }
                }
                .accessibilityIdentifier("calendar-event-form")
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: focused) { _, field in
                    if let field { scroll.scrollTo(field, anchor: .center) }
                }
                VStack(spacing: 0) {
                    saveButton
                        .buttonStyle(PrimaryAction())
                        .accessibilityIdentifier("calendar-event-save")
                        .opacity(pickerSheet == nil ? 1 : 0)
                        .allowsHitTesting(pickerSheet == nil)
                        .accessibilityHidden(pickerSheet != nil)
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 6)
                .onCalendarSheetHeightChange { footerHeight = $0 }
                .background(ModalSheetColors.surface, ignoresSafeAreaEdges: .bottom)
            }
            .onGeometryChange(for: CGFloat.self, of: { ceil($0.safeAreaInsets.top) }) { inset in
                if inset > 0 { navigationHeight = inset }
            }
        }
        .onChange(of: measuredHeight, initial: true) { _, height in
            if let height { formHeightChanged?(height) }
        }
        .background {
            if pickerSheet == nil, closeDetails == nil || formHeightChanged != nil, let height = measuredHeight {
                CalendarSheetOnAppearance(duringPresentation: true) { sheet in
                    // A newly presented sheet or pushed editor can keep the previous
                    // detent even after SwiftUI has measured all three parts of the form.
                    let identifier = sheet.detents.first { $0.identifier != .large && $0.identifier != .medium }?.identifier
                        ?? UISheetPresentationController.Detent.Identifier("TheirWeek.eventForm")
                    let fit = {
                        sheet.detents = [.custom(identifier: identifier) { min(height, $0.maximumDetentValue) }]
                        sheet.selectedDetentIdentifier = identifier
                    }
                    if sheet.presentedViewController.isBeingPresented { fit() }
                    else { sheet.animateChanges(fit) }
                }
                .id(height)
            }
        }
        .environment(\.timeZone, day.calendar.timeZone)
        .modalSheetPage()
        .navigationTitle(occurrence == nil ? "New event" : "Edit event")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(closeDetails != nil)
        .toolbarBackground(ModalSheetColors.surface, for: .navigationBar)
        .toolbarBackground(typeSize.isAccessibilitySize ? .visible : .automatic, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                if closeDetails != nil {
                    CalendarSheetBackButton(typeSize.isAccessibilitySize ? "Back" : backTitle, action: { dismiss() })
                        .accessibilityLabel(Text("Back to \(Text(backTitle))"))
                        .accessibilityHint("Discards unsaved changes")
                        .accessibilityIdentifier("calendar-event-back")
                } else if occurrence == nil {
                    Button("Cancel", action: closeEditor)
                }
            }
            .withoutSharedToolbarBackground()
            if occurrence != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    CalendarSheetCloseButton(action: closeEditor)
                        .accessibilityIdentifier("calendar-event-close")
                }
                .withoutSharedToolbarBackground()
            }
        }
        .disabled(saving)
        .confirmationDialog("Delete this event?", isPresented: $removePrompt, titleVisibility: .visible) {
            Button(recurring && scope == .future ? "Delete this and future events" : "Delete event", role: .destructive) {
                Task { await commit(deleting: true) }
            }
        }
        .alert("Event couldn’t be saved", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("OK") { errorText = nil }
        } message: { Text(errorText ?? "") }
    }

    private var titleAndTimingFields: some View {
        VStack(alignment: .leading, spacing: 18) {
            fieldGroup { titleField.id(Field.title) }
            fieldGroup { dateFields }
        }
        .padding(.leading, 14)
        .overlay(alignment: .leading) {
            Capsule()
                .fill(.tint)
                .frame(width: 4)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        }
    }

    private func fieldGroup<Rows: View>(@ViewBuilder _ rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: 0, content: rows)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 2)
            .background(ModalSheetColors.card, in: .rect(cornerRadius: 14))
    }

    @ViewBuilder private var dateFields: some View {
        Toggle(isOn: $value.allDay) {
            Text("All day")
                .fixedSize(horizontal: false, vertical: true)
        }
            .frame(minHeight: 44)
            .onChange(of: value.allDay) { _, allDay in
                if !allDay {
                    if occurrence == nil && value.category == "closure" { value.category = "school" }
                    Self.normalizeMidnightEnd(in: &value, day: day)
                }
            }
        Divider()
        if value.allDay {
            datesRow
            if occurrence == nil {
                Divider()
                Toggle("School closure", isOn: Binding(
                    get: { value.category == "closure" },
                    set: { value.category = $0 ? "closure" : "school" }
                ))
                .frame(minHeight: 44)
            }
        } else {
            endpointRow(.start)
            Divider()
            endpointRow(.end)
        }
        if !value.hasValidDates(in: day) {
            Text(value.allDay ? "End date must be on or after the start date." : "The event must end after it starts.")
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 6)
                .accessibilityIdentifier("event-interval-error")
        }
    }

    private func editOptions(for occurrence: CalendarOccurrence) -> some View {
        fieldGroup {
            DisclosureGroup(isExpanded: $moreOptionsExpanded) {
                VStack(alignment: .leading, spacing: 0) {
                    optionPicker("Category", selection: $value.category, choices: ["school", "closure", "other"]) { category in
                        switch category {
                        case "school": "School"
                        case "closure": "School closure"
                        case "other": "Other"
                        default: LocalizedStringKey(category)
                        }
                    }
                    .accessibilityIdentifier("event-category")
                    weeklyToggle.disabled(recurring && scope == .one).frame(minHeight: 44)
                    if recurring {
                        optionPicker("Apply changes to", selection: $scope, choices: EventScope.allCases) {
                            LocalizedStringKey($0.rawValue)
                        }
                        .accessibilityIdentifier("event-repeat-scope")
                    }
                    Divider().padding(.vertical, 4)
                    CalendarExportAction(value: occurrence.value, key: "event/" + occurrence.id)
                    Button(role: .destructive) {
                        focused = nil
                        removePrompt = true
                    } label: {
                        Text("Delete event")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.borderless)
                    .tint(.red)
                }
            } label: {
                Text("More options")
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(.rect)
            }
        }
    }

    private var saveButton: some View {
        Button("Save") { Task { await commit(deleting: false) } }
            .disabled(!canSave)
    }

    @ViewBuilder
    private func optionPicker<Value: Hashable>(_ title: LocalizedStringKey, selection: Binding<Value>,
                                               choices: [Value], name: @escaping (Value) -> LocalizedStringKey) -> some View {
        Menu {
            Picker(title, selection: selection) {
                ForEach(choices, id: \.self) { choice in Text(name(choice)).tag(choice) }
            }
            .pickerStyle(.inline)
        } label: {
            LabeledContent {
                HStack(spacing: 6) {
                    Text(name(selection.wrappedValue))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.footnote)
                        .accessibilityHidden(true)
                }
                .foregroundStyle(.tint)
            } label: { Text(title).foregroundStyle(.primary) }
            .labeledContentStyle(EventFieldLabelStyle())
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(name(selection.wrappedValue)))
    }

    @ViewBuilder private var weeklyToggle: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 6) {
                Button { value.weekly.toggle() } label: {
                    Text("Repeat weekly")
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHidden(true)
                Toggle("Repeat weekly", isOn: $value.weekly)
                    .labelsHidden()
            }
        } else {
            Toggle("Repeat weekly", isOn: $value.weekly)
        }
    }

    private var titleField: some View {
        let title = Binding<String> {
            value.title
        } set: { edited in
            // A wrapping native field can deliver the software Done key as a newline
            // at the insertion point. Preserve the title, including any selected text.
            if typeSize.isAccessibilitySize, focused == .title, edited.contains(where: \.isNewline) {
                let insertions = edited.difference(from: value.title).insertions
                if insertions.count == 1, case .insert(_, let character, _) = insertions[0], character.isNewline {
                    focused = nil
                    return
                }
            }
            value.title = edited
        }
        return VStack(alignment: .leading, spacing: 2) {
            if !value.title.isEmpty {
                Text("Event title").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
            }
            TextField("Event title", text: title, prompt: Text("Event title").foregroundColor(.secondary),
                      axis: typeSize.isAccessibilitySize ? .vertical : .horizontal)
                .focused($focused, equals: .title)
                .textInputAutocapitalization(.sentences)
                .submitLabel(.done)
                .onSubmit { focused = nil }
                .accessibilityLabel("Event title")
        }
        .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
        .contentShape(.rect)
        .onTapGesture { focused = .title }
    }

    private var datesRow: some View {
        let summary: String
        if let start = day.date(value.date), let end = day.date(value.endDate ?? value.date), end >= start {
            var style = Date.IntervalFormatStyle().month(.abbreviated).day().year().locale(locale)
            style.calendar = displayCalendar
            style.timeZone = day.calendar.timeZone
            // Format the two displayed dates, including the last day of the event.
            summary = style.format(start..<end).components(separatedBy: "–")
                .map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "–")
        } else {
            summary = String(localized: "Select dates")
        }
        return Button {
            focused = nil
            pickerSheet = .dates(occurrence == nil ? .start : .end)
        } label: {
            LabeledContent {
                HStack(spacing: 6) {
                    Text(summary).fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .accessibilityHidden(true)
                }
                .foregroundStyle(.tint)
            } label: { Text("Dates").foregroundStyle(.primary) }
            .labeledContentStyle(EventFieldLabelStyle())
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Dates")
        .accessibilityValue(summary)
        .accessibilityIdentifier("event-dates")
    }

    private func endpointDate(_ endpoint: Endpoint) -> Date {
        let key = endpoint == .start ? value.date : (value.endDate ?? value.date)
        return day.date(key) ?? day.calendar.startOfDay(for: today)
    }

    private func endpointMinute(_ endpoint: Endpoint) -> Int {
        endpoint == .start ? value.minute : value.endMinute
    }

    private func endpointRow(_ endpoint: Endpoint) -> some View {
        let isStart = endpoint == .start
        let rowLabel: LocalizedStringKey = isStart ? "Starts" : "Ends"
        let suffix = isStart ? "Starts" : "Ends"
        let date = endpointDate(endpoint)
        let dateText = day.format(date, style: .dateTime.month(.abbreviated).day().year().locale(locale))
        let time = day.eventTime(on: date, minute: endpointMinute(endpoint))
        let timeText = day.format(time, style: .dateTime.hour().minute().locale(locale))
        let dateButton = endpointButton(.dates(endpoint), label: isStart ? "Start date" : "End date",
                                        value: dateText, id: "event-date-" + suffix)
        let timeButton = endpointButton(.time(endpoint), label: isStart ? "Start time" : "End time",
                                        value: timeText, id: "event-time-" + suffix)
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) :
            AnyLayout(HStackLayout(spacing: 5))
        return layout {
            Text(rowLabel).accessibilityHidden(true)
            if !typeSize.isAccessibilitySize { Spacer(minLength: 2) }
            dateButton
            timeButton
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    }

    private func endpointButton(_ sheet: PickerSheet, label: LocalizedStringKey, value: String, id: String) -> some View {
        Button {
            focused = nil
            pickerSheet = sheet
        } label: {
            Text(value)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(pickerSheet == sheet ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Color(uiColor: .tertiarySystemFill), in: .rect(cornerRadius: 14))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
        .accessibilityValue(value)
        .accessibilityIdentifier(id)
    }

    @ViewBuilder private var childrenRow: some View {
        if children.count > 1 || (children.count == 1 && selectedChildren.isEmpty) {
            Button {
                focused = nil
                pickerSheet = .children
            } label: {
                LabeledContent {
                    HStack(spacing: 6) {
                        childSummary
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).accessibilityHidden(true)
                    }.foregroundStyle(.tint)
                } label: { Text("Children").foregroundStyle(.primary) }
                .labeledContentStyle(EventFieldLabelStyle())
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Children")
            .accessibilityValue(spokenChildren)
            .accessibilityIdentifier("event-children")
        } else {
            LabeledContent("Children", value: spokenChildren)
                .labeledContentStyle(EventFieldLabelStyle())
                .frame(minHeight: 44)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Children")
                .accessibilityValue(spokenChildren)
                .accessibilityIdentifier("event-children")
        }
    }

    private var spokenChildren: String {
        if children.count > 1 && selectedChildren.count == children.count { return "All children" }
        if selectedChildren.isEmpty { return "Select children" }
        return selectedChildren.map { $0.childPickerName(in: children) }.joined(separator: ", ")
    }

    @ViewBuilder private var childSummary: some View {
        let label = spokenChildren
        if selectedChildren.count > 1 && selectedChildren.count < children.count {
            ViewThatFits(in: .horizontal) {
                Text(label).fixedSize()
                Text("\(selectedChildren.count) children")
            }
        } else {
            Text(label)
        }
    }

    private var locationRow: some View {
        LabeledContent {
            TextField("Add location", text: Binding(get: { value.location ?? "" }, set: { value.location = $0 }),
                      prompt: Text("Add location").foregroundColor(.secondary))
                .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
                .accessibilityLabel("Location")
                .accessibilityIdentifier("event-location")
                .focused($focused, equals: .location)
                .submitLabel(.done)
                .onSubmit { focused = nil }
        } label: { Text("Location") }
        .labeledContentStyle(EventFieldLabelStyle())
        .frame(minHeight: 44)
        .contentShape(.rect)
        .onTapGesture { focused = .location }
    }

    private func adultName(for id: String) -> String {
        if let person = adults.first(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }) { return person.name }
        let recorded = value.assignedAdultIDs.count == 1 ? value.responsibleAdultName : nil
        return store.caregiverDisplayName(for: id, savedName: recorded) ?? String(localized: "Former family member")
    }

    private var adultOptions: [CaregiverPickerOption<String?>] {
        var people = adults
        for id in value.assignedAdultIDs where !people.contains(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }) {
            people.append((id, adultName(for: id)))
        }
        var options = people.map { person in
            CaregiverPickerOption<String?>(value: person.id,
                name: store.caregiverPickerName(for: person.id, name: person.name, among: people), personID: person.id)
        }
        if value.assignedAdultIDs.isEmpty, FamilyMember.recordedName(value.responsibleAdultName) != nil {
            let name = store.caregiverDisplayName(for: nil, savedName: value.responsibleAdultName)
                ?? String(localized: "Former family member")
            options.append(CaregiverPickerOption(value: nil, name: name, personID: nil))
        }
        return options
    }

    private var selectedAdultOptions: [CaregiverPickerOption<String?>] {
        let ids = Set(value.assignedAdultIDs.map { $0.lowercased() })
        return adultOptions.filter { $0.value.map { ids.contains($0.lowercased()) } ?? ids.isEmpty }
    }

    private var adultRow: some View {
        let selected = selectedAdultOptions
        let names = selected.isEmpty ? String(localized: "Unassigned") : selected.map(\.name).formatted(.list(type: .and).locale(locale))
        return Button {
            focused = nil
            pickerSheet = .adults
        } label: {
            LabeledContent {
                HStack(spacing: 6) {
                    if selected.count > 1 {
                        ViewThatFits(in: .horizontal) {
                            Text(names).fixedSize(horizontal: true, vertical: false)
                            Text("\(selected.count) adults")
                        }
                    } else {
                        Text(names).fixedSize(horizontal: false, vertical: true)
                    }
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).accessibilityHidden(true)
                }
                .foregroundStyle(selected.isEmpty ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
            } label: {
                Text("Responsible adults").foregroundStyle(.primary)
            }
            .labeledContentStyle(EventFieldLabelStyle())
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Responsible adults")
        .accessibilityValue(names)
        .accessibilityIdentifier("event-responsible-adult")
    }

    private func commit(deleting: Bool) async {
        guard !saving, deleting || canSave else { return }
        saving = true
        var saved = value
        saved.title = saved.title.trimmed
        if saved.childIDs != nil { saved.childIDs = selectedChildren.map(\.id) }
        saved.location = saved.location.flatMap { $0.trimmed.isEmpty ? nil : $0.trimmed }
        do {
            if let occurrence {
                let summary = (deleting ? "Remove " : "Update ") + saved.title + " · " + saved.date
                if deleting && !recurring {
                    try await store.submitOrdinaryEvent(occurrence.record, deleting: true, description: summary)
                } else {
                    let updated = try EventSchedule.changing(occurrence, to: deleting ? nil : saved, scope: scope)
                    try await store.submitOrdinaryEvent(updated, description: summary)
                }
            } else {
                var event = newEvent
                event.payload = saved.payload
                try await store.submitOrdinaryEvent(event, description: "Add " + saved.title + " · " + saved.date)
            }
            dismiss()
        } catch {
            saving = false
            errorText = error.localizedDescription
        }
    }
}

private struct CalendarEventAdultsPicker: View {
    let options: [CaregiverPickerOption<String?>]
    let apply: ([String?]) -> Void
    @State private var checked: Set<String?>

    init(options: [CaregiverPickerOption<String?>], selected: [String?], apply: @escaping ([String?]) -> Void) {
        self.options = options
        self.apply = apply
        _checked = State(initialValue: Set(selected))
    }

    var body: some View {
        CalendarEventPickerSheet(title: "Responsible adults", doneID: "event-adults-done",
                                 initialContentHeight: CGFloat(options.count) * 52 + 24,
                                 apply: { apply(options.map(\.value).filter(checked.contains)) }) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(options) { option in
                    if option.id != options.first?.id { Divider() }
                    CalendarEventChecklistRow(selected: checked.contains(option.value), verticalPadding: 4) {
                        toggle(option.value)
                    } label: {
                        CaregiverAvatarRow(personID: option.personID, name: option.name, size: .primary) {
                            Text(option.name)
                        }
                    }
                    .accessibilityIdentifier("event-adult-" + (option.personID ?? "recorded-name"))
                }
            }
            .padding(.horizontal, 16)
            .background(ModalSheetColors.card, in: .rect(cornerRadius: 14))
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }

    private func toggle(_ id: String?) {
        if checked.contains(id) {
            checked.remove(id)
        } else {
            // A legacy name without an account ID can be retained or replaced by actual members.
            if id == nil { checked.removeAll() } else { checked.remove(nil) }
            checked.insert(id)
        }
    }
}

private struct EventFieldLabelStyle: LabeledContentStyle {
    @Environment(\.dynamicTypeSize) private var typeSize

    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                configuration.label
                configuration.content
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            LabeledContent(configuration).labeledContentStyle(.automatic)
        }
    }
}
