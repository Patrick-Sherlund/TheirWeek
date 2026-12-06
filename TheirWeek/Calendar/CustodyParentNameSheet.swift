import SwiftUI

struct CustodyParentNameSheet: View {
    let parentID: String
    @Environment(AppStore.self) private var store
    @Environment(Appearance.self) private var appearance
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var firstName = ""
    @State private var error: String?
    @State private var saving = false
    @State private var contentHeight: CGFloat = 230
    @FocusState private var focus: Field?

    private enum Field { case firstName }
    private var title: LocalizedStringKey { parentID == store.accountID ? "Add parent name" : "Add co-parent name" }

    var body: some View {
        let palette = FamilySetupPalette(scheme: scheme, contrast: contrast)
        let accent = appearance.familySetupAccent(for: scheme)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title).font(.title.bold()).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 4)
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.title3.weight(.medium))
                            .frame(width: 44, height: 44).contentShape(.rect)
                    }
                    .buttonStyle(.plain).foregroundStyle(accent)
                    .accessibilityLabel("Close").accessibilityIdentifier("schedule-parent-name-close")
                }
                WeekInput("First name", focus: $focus, equals: .firstName, presentation: .familySetup) {
                    TextField("", text: $firstName)
                        .textContentType(.givenName)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                        .focused($focus, equals: .firstName)
                        .submitLabel(.done)
                        .onSubmit {
                            guard !firstName.trimmed.isEmpty else { return }
                            Task { await save() }
                        }
                        .accessibilityIdentifier("schedule-parent-first-name")
                }
                if let error {
                    Text(error).font(.subheadline)
                        .accessibilityIdentifier("schedule-parent-name-error")
                }
                Button("Save name") { Task { await save() } }
                    .buttonStyle(PrimaryAction())
                    .disabled(firstName.trimmed.isEmpty || saving)
                    .accessibilityIdentifier("schedule-parent-name-save")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18).padding(.top, 20).padding(.bottom, 18)
            .onGeometryChange(for: CGFloat.self, of: { ceil($0.size.height) }) { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .foregroundStyle(palette.ink).tint(accent)
        .modalSheetSurface()
        .presentationDragIndicator(.visible)
        .presentationDetents([.height(contentHeight)])
        .modalSheetBackdrop { dismiss() }
        .onChange(of: firstName) { error = nil }
    }

    private func save() async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do {
            try await store.saveCustodyName(firstName, for: parentID)
            dismiss()
        } catch {
            self.error = error.localizedDescription
            AccessibilityNotification.Announcement(error.localizedDescription).post()
        }
    }
}
