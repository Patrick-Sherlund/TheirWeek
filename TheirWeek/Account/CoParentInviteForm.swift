import SwiftUI

struct CoParentInviteForm: View {
    private typealias Field = CoParentContact.Field

    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var textSize
    @FocusState private var focused: Field?
    @State private var contact = CoParentContact()
    @State private var invalidField: Field?
    @State private var notice: String?
    @State private var retrySend = false
    @State private var working = false
    @State private var cancelling: CoParentEmailReceipt?

    var onComplete: () -> Void = {}
    var onConnect: (() -> Void)?
    var completionTitle = "Done"
    var onBack: (() -> Void)?
    var onSkip: (() -> Void)?
    var managingInvitation = false
    @State private var presentingNewInvitation = false

    private var scope: CoParentInviteScope { store.coParentInviteScope }
    private var connected: Bool { store.signedIn && scope.family != nil }
    private var draft: CoParentInviteDraft? { store.coParentInviteBook.current(scope) }
    private var receipt: CoParentEmailReceipt? {
        guard connected, store.role == "parent", !working, !retrySend, (managingInvitation || draft?.editingContact == nil),
              let receipt = draft?.emailReceipt else { return nil }
        switch receipt.status {
        case .sent, .claimed, .joined, .needsVerification: return receipt
        case .expired, .cancelled: return nil
        }
    }
    private var existingParent: FamilyMember? {
        guard connected else { return nil }
        return store.members.first { $0.role == "parent" && $0.id != store.accountID }
    }
    private var submitTitle: String {
        if working { return "Sending invitation…" }
        if retrySend { return "Retry sending" }
        if connected { return onSkip == nil ? "Send invitation" : "Invite co-parent" }
        return "Save contact"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if let receipt {
                    receiptBody(receipt)
                        .padding(.top, onBack != nil && !textSize.isAccessibilitySize ? 44 : 0)
                } else {
                    Text(connected ? "Invite a co-parent" : "Add a co-parent")
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                    if connected && store.role != "parent" {
                        Text("A parent in this family can invite a co-parent.")
                    } else if let other = existingParent {
                        Text("\(store.caregiverDisplayName(for: other.id) ?? "Co-parent") is already a co-parent in this family.")
                    } else if managingInvitation {
                        Button("Invite a co-parent") { presentingNewInvitation = true }
                            .buttonStyle(PrimaryAction())
                    } else {
                        contactFields
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .top, spacing: 0) {
            if receipt == nil, onBack != nil || onSkip != nil {
                HStack {
                    if let onBack {
                        Button(action: onBack) {
                            Label("Back", systemImage: "chevron.left")
                                .frame(minHeight: 44)
                                .contentShape(.rect)
                        }
                        .foregroundStyle(.primary)
                    }
                    Spacer()
                    if let onSkip {
                        Button(action: onSkip) {
                            Text("Skip for now").frame(minHeight: 44).contentShape(.rect)
                        }
                    }
                }
                .disabled(working)
                .padding(.horizontal, 20)
                .background(.background)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if receipt != nil || existingParent != nil {
                Button(completionTitle, action: onComplete)
                    .buttonStyle(PrimaryAction())
                    .accessibilityIdentifier("invite-complete")
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background(.background)
                    .confirmationActionBar()
            }
        }
        .onChange(of: scope.key, initial: true) { _, _ in
            focused = nil
            invalidField = nil
            notice = nil
            retrySend = false
            contact = (draft?.editingContact ?? draft?.contact ?? CoParentContact()).emailOnly
        }
        .onChange(of: draft?.editingContact) { _, editing in
            if let editing { contact = editing.emailOnly }
        }
        .task(id: scope.key) { await refreshReceipt() }
        .onChange(of: store.lastChecked) { _, _ in
            if scenePhase == .active { Task { await refreshReceipt() } }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refreshReceipt() } }
        }
        .onChange(of: focused) { previous, _ in
            if let previous, invalidField == nil, !contact.value(for: previous).trimmed.isEmpty,
               contact.issue(for: previous) != nil {
                invalidField = previous
            }
        }
        .onChange(of: contact) { _, updated in
            if let invalidField, updated.issue(for: invalidField) == nil { self.invalidField = nil }
            notice = nil
            retrySend = false
        }
        .requestFeedbackSheet(isPresented: $presentingNewInvitation) {
            CalendarInvitationSheet(isSetupCompletion: false)
        }
        .confirmationDialog("Cancel this invitation?", isPresented: Binding(
            get: { cancelling != nil }, set: { if !$0 { cancelling = nil } }
        ), presenting: cancelling) { receipt in
            Button("Cancel invitation", role: .destructive) {
                let origin = scope
                Task {
                    do {
                        _ = try await store.rpc("decide_invite", ["p_id": receipt.id.uuidString, "p_approve": false])
                        try await store.refreshCoParentInvitation(in: origin)
                    } catch { if scope == origin { store.message = error.localizedDescription } }
                }
            }
            Button("Keep invitation", role: .cancel) {}
        }
    }

    @ViewBuilder private var contactFields: some View {
        if store.coParentInviteBook.canImport(scope) {
            Button("Use saved contact") {
                do { contact = try store.coParentInviteBook.importContact(scope).contact.emailOnly }
                catch { notice = error.localizedDescription }
            }
        }
        VStack(alignment: .leading, spacing: 18) {
            field("First name", .first) {
                TextField("", text: entry($contact.firstName, next: .last), axis: inputAxis)
                    .textContentType(.givenName)
                    .textInputAutocapitalization(.words)
                    .submitLabel(.next)
                    .onSubmit { focused = .last }
                    .accessibilityIdentifier("invite-first-name")
            }
            field("Last name", .last) {
                TextField("", text: entry($contact.lastName, next: .destination), axis: inputAxis)
                    .textContentType(.familyName)
                    .textInputAutocapitalization(.words)
                    .submitLabel(.next)
                    .onSubmit { focused = .destination }
                    .accessibilityIdentifier("invite-last-name")
            }
            field("Email address", .destination) {
                TextField("", text: entry($contact.destination, next: nil), axis: inputAxis)
                    .keyboardType(.emailAddress)
                    .textContentType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .submitLabel(.done)
                    .onSubmit { focused = nil }
                    .accessibilityIdentifier("invite-destination")
            }
        }
        .disabled(working)
        VStack(alignment: .leading, spacing: 12) {
            if let notice {
                Text(notice)
                    .font(.callout)
                    .accessibilityIdentifier("invite-status")
            }
            Button(action: submit) {
                HStack(spacing: 8) {
                    if working { ProgressView().accessibilityHidden(true) }
                    Text(submitTitle)
                }
            }
            .buttonStyle(PrimaryAction())
            .disabled(working)
            .accessibilityIdentifier("invite-primary")
            if !connected, store.offersAccountSignIn, let onConnect {
                Button("Sign in to invite") {
                    do {
                        try store.coParentInviteBook.stageForSignIn(contact, from: scope)
                        focused = nil
                        onConnect()
                    } catch { notice = error.localizedDescription }
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .accessibilityIdentifier("invite-connect")
            }
        }
        .padding(.top, 8)
    }

    private var inputAxis: Axis { textSize.isAccessibilitySize ? .vertical : .horizontal }

    private func entry(_ text: Binding<String>, next: Field?) -> Binding<String> {
        guard textSize.isAccessibilitySize else { return text }
        // A vertical TextField inserts a newline for Return. Keep these single-value
        // fields wrapping visually and advance through them in the same order.
        return Binding(get: { text.wrappedValue }, set: { edited in
            if edited.count == text.wrappedValue.count + 1, edited.contains(where: \.isNewline),
               edited.filter({ !$0.isNewline }) == text.wrappedValue {
                focused = next
            } else {
                text.wrappedValue = edited
            }
        })
    }

    private func field<Content: View>(_ label: String, _ field: Field, @ViewBuilder content: () -> Content) -> some View {
        let issue = invalidField == field ? contact.issue(for: field) : nil
        return VStack(alignment: .leading, spacing: 5) {
            WeekInput(label, focus: $focused, equals: field, isInvalid: issue != nil) {
                content()
                    .focused($focused, equals: field)
                    .autocorrectionDisabled()
                    .accessibilityHint(issue ?? "")
            }
            if let issue {
                Text(issue)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("invite-error")
            }
        }
    }

    private func receiptBody(_ receipt: CoParentEmailReceipt) -> some View {
        let joinedMember = store.members.first {
            $0.memberID == receipt.acceptedMemberID && $0.familyID == scope.family && $0.role == "parent"
        }
        let joinedName = store.caregiverDisplayName(for: joinedMember?.id) ?? "Co-parent"
        let heading: String
        let description: String
        switch receipt.status {
        case .claimed, .needsVerification:
            heading = "Invitation needs verification"
            description = "Cancel this invitation and send a new one to verify the recipient’s account."
        case .joined:
            heading = "Joined"
            description = "\(joinedName) joined the family."
        default:
            heading = "Invitation sent"
            description = PersonNameInput.givenName(firstName: receipt.firstName).map { "Waiting for \($0) to join." } ?? "Pending acceptance"
        }
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: receipt.status == .needsVerification || receipt.status == .claimed
                      ? "exclamationmark.circle" : "checkmark.circle.fill")
                    .foregroundStyle(.tint).accessibilityHidden(true)
                Text(heading)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("invite-status")
            }
            .font(.largeTitle.bold())
            if receipt.status == .joined, onBack == nil, onSkip == nil {
                CaregiverAvatarRow(personID: joinedMember?.id, name: joinedName, size: .primary) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(description).font(.title3)
                        receiptEmail(receipt)
                    }
                }
                .accessibilityElement(children: .combine)
            } else {
                Text(description).font(.title3)
                receiptEmail(receipt)
            }
            if receipt.status != .joined {
                Button("Cancel invitation", role: .destructive) { cancelling = receipt }
            }
        }
    }

    private func receiptEmail(_ receipt: CoParentEmailReceipt) -> some View {
        Text(receipt.email)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("invite-receipt-email")
    }

    private func submit() {
        guard !working else { return }
        if let field = contact.firstInvalidField {
            invalidField = field
            focused = field
            if let message = contact.issue(for: field) {
                AccessibilityNotification.Announcement(message).post()
            }
            return
        }
        focused = nil
        invalidField = nil
        notice = nil
        let origin = scope
        let recipient = contact.normalized
        if connected {
            working = true
            retrySend = false
            Task {
                defer { working = false }
                do { _ = try await store.sendCoParentInvitation(recipient, in: origin) }
                catch {
                    guard origin == scope else { return }
                    notice = error.localizedDescription
                    retrySend = true
                }
            }
        } else {
            do {
                let saved = draft?.preparing(recipient) ?? CoParentInviteDraft(contact: recipient)
                try store.coParentInviteBook.save(saved, scope: origin)
                onComplete()
            } catch { notice = error.localizedDescription }
        }
    }

    private func refreshReceipt() async {
        let origin = scope
        do {
            try await store.refreshCoParentInvitation(in: origin)
            if origin == scope, draft?.editingContact == nil, let saved = draft?.emailReceipt,
               (saved.status == .expired || saved.status == .cancelled), contact == CoParentContact() {
                contact = saved.contact
            }
        } catch {
            // A temporary status lookup failure leaves the last confirmed receipt or current form visible.
        }
    }
}


extension CoParentEmailReceipt {
    var familySettingsStatus: String? {
        switch status {
        case .sent: return "Pending acceptance"
        case .claimed, .needsVerification: return "Needs verification"
        case .joined: return "Joined"
        case .expired, .cancelled: return nil
        }
    }
}
