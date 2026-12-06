import SwiftUI

struct ChangeRequestEditor: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    let child: String
    var counter: FamilyRecord?
    var embedded = false
    @State var start: Date
    @State var end: Date
    @State var replacement: String
    var onSent: ((FamilyRecord) -> Void)? = nil
    @State private var newProposal = FamilyRecord(kind: "proposal", payload: [:])
    @State private var note: String = ""
    @FocusState private var noteFocused: Bool
    @State private var errorText: String?
    @State private var saving = false
    private var day: FamilyDay { FamilyDay(zone: store.familyZone) }
    private var title: String { counter == nil ? "Change request" : "Counterproposal" }
    private var draft: FamilyRecord {
        var record = counter ?? newProposal
        record.payload = ["status": "pending", "proposer": store.accountID, "child": child, "type": "exception",
                          "start": day.key(start), "end": day.key(end), "replacement": replacement, "note": note,
                          "baseRevision": counter?.payload["baseRevision"] ?? String(store.approvedRevision), "title": "Day change"]
        return record
    }
    private var conflict: String? {
        guard let match = ScheduleRequestScope.firstOverlap(for: draft, records: store.records, day: day),
              let date = day.date(match.date) else { return nil }
        return "A pending schedule request already includes \(day.shortDate(date)). Choose another date."
    }

    var body: some View {
        if embedded {
            form
        } else {
            NavigationStack { form }
                .modalSheetSurface()
        }
    }

    private var form: some View {
        ScrollViewReader { scroll in
            Form {
                Section {
                    DatePicker("From", selection: $start, displayedComponents: .date)
                    DatePicker("Through", selection: $end, in: start..., displayedComponents: .date)
                    RequestCaregiverPicker(title: "Stays with", selection: $replacement,
                                           parentIDs: store.members.filter { $0.role == "parent" }.map(\.id), proposal: counter)
                    RequestNoteField(note: $note, focused: $noteFocused, scroll: scroll)
                    if let feedback = conflict ?? errorText { Text(feedback).foregroundStyle(.primary) }
                }
                .listRowBackground(ModalSheetColors.card)
            }
            .scrollContentBackground(.hidden)
            .onChange(of: noteFocused) {
                if noteFocused { scroll.scrollTo("finish-note", anchor: .bottom) }
            }
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { _ in
                if noteFocused { scroll.scrollTo("finish-note", anchor: .bottom) }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if typeSize.isAccessibilitySize && !noteFocused {
                Text(title)
                    .font(.title2.bold())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 6)
                    .background(ModalSheetColors.surface)
                    .accessibilityAddTraits(.isHeader)
            }
        }
        .environment(\.timeZone, store.familyZone)
        .modalSheetPage()
        .navigationTitle(typeSize.isAccessibilitySize ? "" : title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(errorText == nil ? "Send" : "Retry") { Task { await submit() } }
                    .buttonStyle(PrimaryAction(.toolbar))
                    .disabled(saving || conflict != nil || store.coParentID == nil || !store.online)
            }
            .withoutSharedToolbarBackground()
        }
        .onChange(of: start) { if end < start { end = start } }
        .navigationBarBackButtonHidden(embedded)
        .modalSheetBackdrop {
            if !saving { dismiss() }
        }
    }
    private func submit() async {
        guard !saving, start <= end, conflict == nil else { return }
        saving = true
        defer { saving = false }
        var request = draft
        do {
            try ScheduleRequestScope.recordCaregiverNames(in: &request, store: store)
            try await store.save(request)
            if let onSent { onSent(store.records.first(where: { $0.id == request.id }) ?? request) }
            else { dismiss() }
        } catch { errorText = error.localizedDescription }
    }
}

/// Both new proposals and counterproposals edit the same caregiver IDs.
struct RequestCaregiverPicker: View {
    let title: String
    @Binding var selection: String
    let parentIDs: [String]
    let proposal: FamilyRecord?
    @Environment(AppStore.self) private var store

    private var selectedName: String? {
        guard !selection.isEmpty else { return nil }
        if let proposal, let name = ScheduleRequestScope.participantName(selection, in: proposal, store: store) {
            return name
        }
        return store.custodyName(selection)
    }

    private var options: [CaregiverPickerOption<String>] {
        var items = parentIDs.map { id in
            CaregiverPickerOption(value: id, name: store.custodyName(id), personID: id)
        }
        if let selectedName, !parentIDs.contains(selection) {
            items.insert(CaregiverPickerOption(value: selection, name: selectedName, personID: selection,
                                               isEnabled: false), at: 0)
        }
        return items
    }

    var body: some View {
        CaregiverPickerMenu(title: title, selection: $selection, options: options) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text(title).fixedSize()
                    Spacer(minLength: 8)
                    selectedValue.fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                    selectedValue
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(selectedName ?? "")
    }

    private var selectedValue: some View {
        HStack(spacing: 4) {
            if let selectedName {
                CaregiverAvatarRow(personID: selection, name: selectedName) {
                    Text(selectedName).foregroundStyle(.tint)
                }
            }
            Image(systemName: "chevron.up.chevron.down")
                .font(.caption.weight(.semibold))
                .accessibilityHidden(true)
        }
        .foregroundStyle(.secondary)
    }
}

/// Entry from the calendar toolbar, a request row, or a notification.
struct ProposalDetail: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppStore.self) private var store
    let proposalID: String

    var body: some View {
        let record = store.records.first { $0.id == proposalID }
        let isPendingSwap = record?.payload["type"] == "swap" && record?.payload["status"] == "pending"
        NavigationStack {
            PendingScheduleRequestDetail(proposalID: proposalID, backTitle: nil,
                                         back: { dismiss() }, close: { dismiss() })
        }
        .fittingPendingSwapSheet(initialHeight: isPendingSwap ? 470 : nil)
        .presentationDragIndicator(.visible)
        .modalSheetSurface()
    }
}

struct RequestNoteField: View {
    @Binding var note: String
    let focused: FocusState<Bool>.Binding
    let scroll: ScrollViewProxy

    var body: some View {
        WeekInput("Note (optional)", focus: focused) {
            TextField("", text: $note, axis: .vertical)
                .lineLimit(1...5)
                .focused(focused)
                .accessibilityIdentifier("change-request-note")
        }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { _ in
            if focused.wrappedValue { scroll.scrollTo("finish-note", anchor: .bottom) }
        }
        if focused.wrappedValue {
            HStack {
                Spacer()
                Button("Done") { focused.wrappedValue = false }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("change-note-done")
            }
            .id("finish-note")
        }
    }
}
