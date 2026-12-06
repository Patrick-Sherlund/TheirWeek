import SwiftUI

struct ScheduleHistoryFilterSheet: View {
    private enum Field: Hashable {
        case outcome, requestType, child

        var title: LocalizedStringKey {
            switch self {
            case .outcome: "Outcome"
            case .requestType: "Request type"
            case .child: "Child"
            }
        }

        var identifier: String {
            switch self {
            case .outcome: "history-filter-outcome"
            case .requestType: "history-filter-type"
            case .child: "history-filter-child"
            }
        }
    }

    let children: [FamilyRecord]
    let apply: (ScheduleHistoryFilters) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var draft: ScheduleHistoryFilters
    @State private var field: Field?

    init(filters: ScheduleHistoryFilters, children: [FamilyRecord], apply: @escaping (ScheduleHistoryFilters) -> Void) {
        self.children = children
        self.apply = apply
        _draft = State(initialValue: filters)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    VStack(spacing: 0) {
                        fieldRow(.outcome, value: draft.outcome?.title ?? String(localized: "All outcomes"))
                        Divider().padding(.horizontal, 14)
                        fieldRow(.requestType, value: draft.type?.title ?? String(localized: "All types"))
                        Divider().padding(.horizontal, 14)
                        fieldRow(.child, value: selectedChildName)
                    }
                    .background(ModalSheetColors.card, in: .rect(cornerRadius: 16))

                    Button { draft = ScheduleHistoryFilters() } label: {
                        Text("Reset filters")
                            .frame(minHeight: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.borderless)
                    .padding(.leading, 6)
                    .accessibilityIdentifier("history-filter-reset")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 20)
            }
            .scrollBounceBehavior(.basedOnSize)
            .modalSheetPage()
            .navigationTitle("Filter history")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(typeSize.isAccessibilitySize ? .hidden : .visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { cancelButton }
                    .withoutSharedToolbarBackground()
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Filter history").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        cancelButton
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.top, 16)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Button("Apply filters") {
                    apply(draft)
                    dismiss()
                }
                .buttonStyle(PrimaryAction())
                .accessibilityIdentifier("history-filter-apply")
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(ModalSheetColors.surface)
                .confirmationActionBar()
            }
            .navigationDestination(item: $field) { choices(for: $0) }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .modalSheetSurface()
        .modalSheetBackdrop { dismiss() }
    }

    private var cancelButton: some View {
        Button { dismiss() } label: {
            Text("Cancel")
                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                .contentShape(.rect)
        }
        .accessibilityIdentifier("history-filter-cancel")
    }

    private var selectedChildName: String {
        guard let id = draft.childID else { return String(localized: "All children") }
        return children.first(where: { $0.id == id }).map(childName) ?? String(localized: "Child")
    }

    private func childName(_ child: FamilyRecord) -> String {
        child.childPickerName(in: children)
    }

    private func fieldRow(_ field: Field, value: String) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 8))
        return Button { self.field = field } label: {
            layout {
                Text(field.title)
                    .foregroundStyle(.primary)
                if !typeSize.isAccessibilitySize { Spacer(minLength: 4) }
                HStack(spacing: 8) {
                    Text(value)
                        .font(.subheadline)
                    Image(systemName: "chevron.forward")
                        .font(.footnote.weight(.semibold))
                        .accessibilityHidden(true)
                }
                .foregroundStyle(.tint)
            }
            .fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(field.title))
        .accessibilityValue(value)
        .accessibilityIdentifier(field.identifier)
    }

    private func choices(for field: Field) -> some View {
        List {
            switch field {
            case .outcome:
                option(String(localized: "All outcomes"), selected: draft.outcome == nil) { draft.outcome = nil }
                ForEach(ScheduleHistoryOutcome.allCases, id: \.self) { outcome in
                    option(outcome.title, selected: draft.outcome == outcome) { draft.outcome = outcome }
                }
            case .requestType:
                option(String(localized: "All types"), selected: draft.type == nil) { draft.type = nil }
                ForEach(ScheduleRequestType.allCases, id: \.self) { type in
                    option(type.title, selected: draft.type == type) { draft.type = type }
                }
            case .child:
                option(String(localized: "All children"), selected: draft.childID == nil) { draft.childID = nil }
                ForEach(children) { child in
                    option(childName(child), selected: draft.childID == child.id) { draft.childID = child.id }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .modalSheetPage()
        .toolbar(.visible, for: .navigationBar)
        .navigationTitle(field.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func option(_ title: String, selected: Bool, choose: @escaping () -> Void) -> some View {
        Button {
            choose()
            field = nil
        } label: {
            HStack(spacing: 8) {
                Text(title).foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if selected {
                    Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityHidden(true)
                }
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .listRowBackground(ModalSheetColors.card)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
