import SwiftUI

struct ParentProfileScreen: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var name: PersonNameInput
    @State private var saving = false
    @State private var errorMessage: String?
    @FocusState private var field: Field?
    private let account: String
    private let editing: Bool

    private enum Field { case first, last }

    init(name: PersonNameInput, account: String, editing: Bool = false) {
        _name = State(initialValue: name)
        self.account = account
        self.editing = editing
    }

    var body: some View {
        Form {
            Section("Your name") {
                WeekInput("First name", focus: $field, equals: .first) {
                    TextField("", text: $name.firstName)
                        .accessibilityIdentifier("parent-profile-first-name")
                        .textContentType(.givenName)
                        .focused($field, equals: .first)
                        .submitLabel(.next)
                        .onSubmit { field = .last }
                }
                WeekInput("Last name (optional)", focus: $field, equals: .last) {
                    TextField("", text: $name.lastName)
                        .accessibilityIdentifier("parent-profile-last-name")
                        .textContentType(.familyName)
                        .focused($field, equals: .last)
                        .submitLabel(.done)
                        .onSubmit { field = nil }
                }
            }
            .textInputAutocapitalization(.words)
            .autocorrectionDisabled()
            Section {
                if name.displayName.unicodeScalars.count > 100 {
                    Text("Use 100 characters or fewer for your first and last name together.")
                        .font(.footnote)
                }
                if let errorMessage { Text(errorMessage).font(.callout) }
                Button(editing ? "Save" : "Continue", action: submit)
                    .buttonStyle(PrimaryAction())
                    .disabled(!name.isValid)
                    .accessibilityIdentifier("parent-profile-submit")
            }
        }
        .disabled(saving)
        .navigationTitle("Parent profile")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !editing {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Sign out") {
                        Task { if store.accountID == account { await store.signOut() } }
                    }
                    .disabled(saving)
                }
            }
        }
    }

    private func submit() {
        guard !saving, name.isValid, store.accountID == account else { return }
        saving = true
        errorMessage = nil
        field = nil
        Task {
            defer { saving = false }
            do {
                try await store.saveParentProfile(name, for: account)
                if editing && store.accountID == account { dismiss() }
            } catch {
                guard store.accountID == account else { return }
                let message = error.localizedDescription
                errorMessage = message
                AccessibilityNotification.Announcement(message).post()
            }
        }
    }
}
