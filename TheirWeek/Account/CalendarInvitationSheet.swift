import SwiftUI

private struct SetupInvitationDetent: CustomPresentationDetent {
    static func height(in context: Context) -> CGFloat? {
        context.maxDetentValue < 700 ? 372 : max(348, context.maxDetentValue * 0.42)
    }
}

private struct SettingsInvitationDetent: CustomPresentationDetent {
    static func height(in context: Context) -> CGFloat? {
        max(348, context.maxDetentValue * 0.40)
    }
}

struct CalendarInvitationSheet: View {
    let isSetupCompletion: Bool

    @Environment(AppStore.self) private var store
    @Environment(Appearance.self) private var appearance
    @Environment(\.requestConfirmationOnReturn) private var confirmationOnReturn
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @FocusState private var emailFocused: Bool
    @AccessibilityFocusState(for: .voiceOver) private var headingFocused: Bool
    @State private var email = ""
    @State private var editedEmail = false
    @State private var error: String?
    @State private var invalidEmail = false
    @State private var sending = false
    @State private var showManagement = false
    @State private var confirmedAddress: String?
    @State private var formHeight: CGFloat = 348
    @State private var keyboardCoversArtwork = false
    @State private var coveredBottomInset: CGFloat = 0
    @State private var managementSize: PresentationDetent

    init(isSetupCompletion: Bool) {
        self.isSetupCompletion = isSetupCompletion
        _managementSize = State(initialValue: Self.managementDetent(isSetupCompletion))
    }

    private static func managementDetent(_ isSetup: Bool) -> PresentationDetent {
        isSetup ? .custom(SetupInvitationDetent.self) : .custom(SettingsInvitationDetent.self)
    }

    private var palette: FamilySetupPalette { FamilySetupPalette(scheme: scheme, contrast: contrast) }
    private var accent: Color { appearance.tint(for: scheme) }

    private var horizontalInset: CGFloat {
        // Compact system sheets float inside the screen edges on iOS 26 and later.
        if #available(iOS 26.0, *), !typeSize.isAccessibilitySize { return 12 }
        return 18
    }

    var body: some View {
        Group {
            if showManagement {
                CoParentInviteForm(onComplete: { dismiss() }, managingInvitation: true)
                    .presentationDetents([Self.managementDetent(isSetupCompletion), .large], selection: $managementSize)
                    .onChange(of: typeSize, initial: true) { _, size in
                        if size.isAccessibilitySize { managementSize = .large }
                    }
            } else {
                invitationForm
                    .presentationDetents([.height(formHeight - coveredBottomInset)])
            }
        }
        .tint(accent)
        .interactiveDismissDisabled(sending || confirmedAddress != nil)
        .presentationDragIndicator(.visible)
        .presentationBackground(palette.pageColor)
        .presentationCornerRadius(28)
        .task(id: store.coParentInviteScope) {
            let origin = store.coParentInviteScope
            try? await store.refreshCoParentInvitation(in: origin)
            guard !Task.isCancelled, origin == store.coParentInviteScope, !sending, confirmedAddress == nil else { return }
            if store.coParentInviteBook.current(origin)?.emailReceipt?.familySettingsStatus != nil {
                showManagement = true
            } else {
                restoreInterruptedSend()
            }
        }
        .onChange(of: confirmedAddress) { finishConfirmedSend() }
        .onChange(of: phase) { _, newPhase in
            if newPhase == .active { finishConfirmedSend() }
        }
    }

    private var invitationForm: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if !keyboardCoversArtwork {
                    Image("CalendarInvitationArt")
                        .resizable()
                        .scaledToFit()
                        .overlay {
                            Image("CalendarInvitationArtAccent")
                                .renderingMode(.template)
                                .resizable()
                                .scaledToFit()
                                .foregroundStyle(accent)
                        }
                        .frame(maxWidth: 214)
                        .accessibilityHidden(true)
                }
                Text(isSetupCompletion ? "All set!" : "Invite a co-parent")
                    .font(isSetupCompletion ? .largeTitle.bold() : .title.bold())
                    .foregroundStyle(accent)
                    .padding(.top, keyboardCoversArtwork ? 0 : 7)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($headingFocused)
                    .accessibilityIdentifier("calendar-invite-heading")
                if isSetupCompletion {
                    Text("Invite a co-parent to share this calendar.")
                        .font(.body)
                        .padding(.top, 1)
                }
                emailField
                    .padding(.top, 19)
                if let error {
                    Text(error)
                        .font(.callout)
                        .foregroundStyle(invalidEmail ? .red : .primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 6)
                        .accessibilityIdentifier("invite-error")
                }
                Button(action: submit) {
                    HStack(spacing: 8) {
                        if sending {
                            ProgressView().accessibilityHidden(true)
                        }
                        Text(sending ? "Sending invitation…" : "Send invitation")
                    }
                }
                .buttonStyle(PrimaryAction())
                .disabled(sending)
                .padding(.top, 16)
                .accessibilityIdentifier("invite-primary")

                Button { dismiss() } label: {
                    Text("Maybe later")
                        .font(.headline)
                        .foregroundStyle(accent)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(.rect)
                }
                .disabled(sending)
                .accessibilityIdentifier("calendar-invite-later")
            }
            .foregroundStyle(palette.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, horizontalInset)
            .padding(.top, 24)
            .padding(.bottom, 6)
            .onGeometryChange(for: CGFloat.self, of: { ceil($0.size.height) }) { formHeight = $0 }
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollBounceBehavior(.basedOnSize)
        .ignoresSafeArea(.container, edges: keyboardCoversArtwork ? .bottom : [])
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { change in
            guard let screen = change.object as? UIScreen,
                  let frame = change.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
                  let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                    .first(where: { $0.screen === screen && $0.activationState == .foregroundActive })?.keyWindow else { return }
            // A hardware keyboard can leave a shortcuts bar onscreen. Keep the illustration
            // until the keyboard actually occupies more vertical space than the artwork.
            let overlap = window.bounds.intersection(screen.coordinateSpace.convert(frame, to: window))
            keyboardCoversArtwork = overlap.height > 90
            // A fixed detent includes the home-indicator inset. When the keyboard covers
            // that edge, let the last row occupy it and count only the form's own padding.
            coveredBottomInset = keyboardCoversArtwork ? window.safeAreaInsets.bottom : 0
        }
        .onAppear {
            if voiceOver { headingFocused = true }
            restoreInterruptedSend()
        }
    }

    private var emailField: some View {
        WeekInput("Co-parent’s email address", focus: $emailFocused, presentation: .familySetup,
                  isInvalid: invalidEmail) {
            TextField("name@example.com", text: emailEntry,
                      axis: typeSize.isAccessibilitySize ? .vertical : .horizontal)
                .keyboardType(.emailAddress)
                .textContentType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit { emailFocused = false }
                .focused($emailFocused)
                .accessibilityIdentifier("invite-destination")
        }
        .disabled(sending)
    }

    private var emailEntry: Binding<String> {
        Binding(get: { email }, set: { value in
            // Multiline fields wrap long addresses and insert a newline for Return.
            if typeSize.isAccessibilitySize, value.last?.isNewline == true, value.dropLast() == email {
                emailFocused = false
                return
            }
            guard value != email else { return }
            editedEmail = true
            email = value
            invalidEmail = false
            error = nil
        })
    }

    private func restoreInterruptedSend() {
        guard !isSetupCompletion, !editedEmail, email.isEmpty,
              let draft = store.coParentInviteBook.current(store.coParentInviteScope),
              draft.attemptedAt != nil, draft.emailReceipt == nil else { return }
        email = draft.contact.destination
        error = "Delivery hasn’t been confirmed. Try again with the same email address."
    }

    private func submit() {
        guard !sending else { return }
        let contact = CoParentContact(destination: email.trimmed)
        guard contact.issue(for: .destination) == nil else {
            invalidEmail = true
            emailFocused = true
            showError("Enter a valid email address.")
            return
        }
        let origin = store.coParentInviteScope
        error = nil
        sending = true
        emailFocused = false
        Task {
            defer { sending = false }
            do {
                let receipt = try await store.sendCoParentInvitation(contact, in: origin)
                guard store.coParentInviteScope == origin else { return }
                switch receipt.status {
                case .sent where receipt.email.caseInsensitiveCompare(contact.destination) == .orderedSame:
                    confirmedAddress = receipt.email
                case .sent, .claimed, .needsVerification, .joined:
                    showManagement = true
                case .cancelled, .expired:
                    showError("This invitation is no longer active. Try sending again.")
                }
            } catch {
                guard store.coParentInviteScope == origin else { return }
                showError(error.localizedDescription)
            }
        }
    }

    private func showError(_ message: String) {
        error = message
        AccessibilityNotification.Announcement(message).post()
    }

    private func finishConfirmedSend() {
        guard phase == .active, let address = confirmedAddress else { return }
        confirmedAddress = nil
        confirmationOnReturn?.wrappedValue = AppConfirmation(text: "Invitation sent to \(address).",
                                                             accessibilityID: "calendar-invite-confirmation")
        dismiss()
    }
}
