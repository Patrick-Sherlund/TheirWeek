import SwiftUI

/// Provides the native header and scrollable picker body, with one Done action.
struct CalendarEventPickerSheet<Content: View>: View {
    let title: LocalizedStringKey
    let doneID: String
    let footerAction: Bool
    let cancel: () -> Void
    let apply: () -> Void
    let content: Content

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var contentHeight: CGFloat
    @State private var headerHeight: CGFloat = 62
    @State private var footerHeight: CGFloat = 0

    init(title: LocalizedStringKey, doneID: String, initialContentHeight: CGFloat,
         footerAction: Bool = false, cancel: @escaping () -> Void = {},
         apply: @escaping () -> Void = {}, @ViewBuilder content: () -> Content) {
        self.title = title
        self.doneID = doneID
        self.footerAction = footerAction
        self.cancel = cancel
        self.apply = apply
        self.content = content()
        _contentHeight = State(initialValue: initialContentHeight)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                content
                    .onGeometryChange(for: CGFloat.self, of: { ceil($0.size.height) }) { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .onGeometryChange(for: CGFloat.self, of: { ceil($0.safeAreaInsets.top) }) { height in
                if height > 0 { headerHeight = height }
            }
            .modalSheetPage()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(typeSize.isAccessibilitySize ? .hidden : .visible, for: .navigationBar)
            .safeAreaInset(edge: .top, spacing: 0) {
                if typeSize.isAccessibilitySize {
                    accessibleHeader
                        .frame(maxWidth: .infinity)
                        .padding(.bottom, 6)
                        .background(ModalSheetColors.surface, ignoresSafeAreaEdges: .top)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if footerAction {
                    doneButton
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .onGeometryChange(for: CGFloat.self, of: { ceil($0.size.height) }) { footerHeight = $0 }
                }
            }
            .toolbar {
                if !typeSize.isAccessibilitySize {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", action: cancelPicker)
                            .accessibilityIdentifier("event-picker-cancel")
                    }
                    .withoutSharedToolbarBackground()
                    if !footerAction {
                        ToolbarItem(placement: .confirmationAction) { doneButton }
                            .withoutSharedToolbarBackground()
                    }
                }
            }
        }
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.height(headerHeight + contentHeight + footerHeight), .large])
        .presentationDragIndicator(.visible)
        .modalSheetSurface()
        .modalSheetBackdrop { dismiss() }
    }

    private var accessibleHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Button(action: cancelPicker) {
                    Text("Cancel").frame(minWidth: 44, minHeight: 44, alignment: .leading)
                }
                .accessibilityIdentifier("event-picker-cancel")
                Spacer(minLength: 0)
                if !footerAction { doneButton }
            }
            .buttonStyle(.borderless)
            .font(.callout)
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
    }

    private var doneButton: some View {
        Button("Done") {
            apply()
            dismiss()
        }
        .buttonStyle(PrimaryAction(footerAction ? .fullWidth : .toolbar))
        .accessibilityIdentifier(doneID)
    }

    private func cancelPicker() {
        cancel()
        dismiss()
    }
}
