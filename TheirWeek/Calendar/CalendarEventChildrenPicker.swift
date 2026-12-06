import SwiftUI

extension FamilyRecord {
    var eventChildName: String {
        CustodySetupChild(self).firstName
    }
}

struct CalendarEventChildrenPicker: View {
    let children: [FamilyRecord]
    let apply: ([String]) -> Void
    let showsCancel: Bool
    let embeddedClose: (() -> Void)?
    let swapEditCancel: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var checked: Set<String>

    init(children: [FamilyRecord], selected: [String], embeddedClose: (() -> Void)? = nil, showsCancel: Bool = false, swapEditCancel: (() -> Void)? = nil, apply: @escaping ([String]) -> Void) {
        self.children = children
        self.showsCancel = showsCancel
        self.apply = apply
        self.embeddedClose = embeddedClose
        self.swapEditCancel = swapEditCancel
        _checked = State(initialValue: Set(selected))
    }

    private func selectAll() { checked = Set(children.map(\.id)) }

    private func finish() {
        apply(children.map(\.id).filter(checked.contains))
        if let swapEditCancel { swapEditCancel() } else { dismiss() }
    }

    private var accessibleHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Children")
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Button(action: { if showsCancel { dismiss() } else { selectAll() } }) {
                    Text(showsCancel ? "Cancel" : "Select all")
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                }
                Spacer(minLength: 0)
                Button("Done", action: finish)
                    .buttonStyle(PrimaryAction(.toolbar))
            }
            .font(.callout)
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
    }

    private var checklist: some View {
        List {
            if showsCancel { Button("Select all", action: selectAll).listRowBackground(ModalSheetColors.card) }
            ForEach(children) { child in
                childRow(child)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    .listRowBackground(ModalSheetColors.card)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .contentMargins(.top, 8, for: .scrollContent)
    }

    private func childRow(_ child: FamilyRecord) -> some View {
        let selected = checked.contains(child.id)
        return CalendarEventChecklistRow(selected: selected) {
            if selected { checked.remove(child.id) } else { checked.insert(child.id) }
        } label: {
            Text(child.childPickerName(in: children))
        }
        .accessibilityIdentifier("event-child-" + child.id)
    }

    var body: some View {
        if let swapEditCancel {
            SwapEditPage(title: "Children", back: false, footerSpace: 58,
                         cancel: swapEditCancel, primaryTitle: "Done", primaryID: "swap-picker-done",
                         enabled: !checked.isDisjoint(with: children.map(\.id)), primary: finish) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Children in this swap").font(.subheadline).foregroundStyle(.secondary)
                        .padding(.leading, 8)
                    VStack(spacing: 0) {
                        ForEach(children) { child in
                            if child.id != children.first?.id { Divider() }
                            childRow(child).padding(.vertical, 3)
                        }
                    }
                    .padding(.horizontal, 14)
                    .background(ModalSheetColors.card, in: .rect(cornerRadius: 15))
                }
                .padding(.horizontal, 12).padding(.top, 10)
            }
        } else if let embeddedClose {
            checklist
                .swapNavigation(title: "Children", backTitle: "Swap days", close: embeddedClose)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    Button("Done", action: finish)
                        .buttonStyle(PrimaryAction())
                        .accessibilityIdentifier("swap-picker-done")
                        .padding(.horizontal, 22).padding(.vertical, 10)
                        .background(ModalSheetColors.surface)
                        .confirmationActionBar()
                }
        } else { standalonePicker }
    }

    private var standalonePicker: some View {
        NavigationStack {
            checklist
            .modalSheetPage()
            .navigationTitle("Children")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(typeSize.isAccessibilitySize ? .hidden : .visible, for: .navigationBar)
            .safeAreaInset(edge: .top, spacing: 0) {
                if typeSize.isAccessibilitySize { accessibleHeader }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(showsCancel ? "Cancel" : "Select all") { if showsCancel { dismiss() } else { selectAll() } }
                }
                .withoutSharedToolbarBackground()
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: finish)
                        .buttonStyle(PrimaryAction(.toolbar))
                }
                .withoutSharedToolbarBackground()
            }
        }
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.height(CGFloat(min(children.count, 5)) * 57 + 104), .large])
        .presentationDragIndicator(.visible)
        .modalSheetSurface()
        .modalSheetBackdrop { dismiss() }
    }
}

struct CalendarEventChecklistRow<Label: View>: View {
    let selected: Bool
    var verticalPadding: CGFloat = 0
    let toggle: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 12) {
                label()
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.vertical, verticalPadding)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
