import SwiftUI

@MainActor @Observable
final class ChildProfileDraft {
    var name = PersonNameInput()
    var error: String?
    private(set) var saving = false
    @ObservationIgnored private var pending: FamilyRecord?

    func save(in store: AppStore) async -> Bool {
        guard !saving else { return false }
        let displayName = name.displayName
        guard !name.firstName.trimmed.isEmpty else {
            error = "Enter the child’s first name."
            return false
        }
        guard !name.lastName.trimmed.isEmpty else {
            error = "Enter the child’s last name."
            return false
        }
        guard name.isValid else {
            error = "Use 100 characters or fewer for the full name."
            return false
        }
        if let pending, pending.familyID == (store.familyID ?? ""), pending.payload["name"] == displayName,
           store.children.contains(where: { $0.id == pending.id }) {
            finish()
            return true
        }
        guard !store.childNames.contains(where: { $0.localizedCaseInsensitiveCompare(displayName) == .orderedSame }) else {
            error = "A child with this name is already in the family."
            return false
        }

        saving = true
        defer { saving = false }
        do {
            let payload = [
                "firstName": name.firstName.trimmed,
                "lastName": name.lastName.trimmed,
                "name": displayName
            ]
            var record = FamilyRecord(kind: "child", payload: payload)
            record.familyID = store.familyID ?? ""
            if let pending, pending.familyID == record.familyID, pending.payload == payload { record = pending }
            pending = record
            try await store.save(record)
            finish()
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    private func finish() {
        name = PersonNameInput()
        pending = nil
        error = nil
    }
}

struct ChildProfiles: View {
    @Environment(AppStore.self) private var store
    @State private var draft = ChildProfileDraft()
    @State private var enteringAnother = false
    @FocusState private var focused: NameField?

    private enum NameField { case first, last }

    var body: some View {
        @Bindable var entry = draft
        Section {
            ForEach(store.children) { child in
                Text(CustodySetupChild(child).firstName)
                    .font(.headline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
            }
            if store.children.isEmpty || enteringAnother || !draft.name.displayName.isEmpty {
                VStack(alignment: .leading, spacing: 16) {
                    WeekInput("First name", focus: $focused, equals: .first) {
                        TextField("", text: $entry.name.firstName)
                            .textContentType(.givenName)
                            .textInputAutocapitalization(.words)
                            .autocorrectionDisabled()
                            .focused($focused, equals: .first)
                            .submitLabel(.next)
                            .onSubmit { focused = .last }
                            .accessibilityIdentifier("child-first-name")
                    }
                    WeekInput("Last name", focus: $focused, equals: .last) {
                        TextField("", text: $entry.name.lastName)
                            .textContentType(.familyName)
                            .textInputAutocapitalization(.words)
                            .autocorrectionDisabled()
                            .focused($focused, equals: .last)
                            .submitLabel(.done)
                            .onSubmit { focused = nil }
                            .accessibilityIdentifier("child-last-name")
                    }
                    if let error = draft.error {
                        Text(error).font(.callout).foregroundStyle(.primary)
                            .accessibilityIdentifier("child-name-error")
                    }
                    Button("Add child") {
                        Task {
                            if await draft.save(in: store) {
                                enteringAnother = false
                                focused = nil
                            }
                        }
                    }
                    .buttonStyle(PrimaryAction(.compact))
                    .disabled(draft.name.displayName.isEmpty)
                }
                .disabled(draft.saving)
                .padding(.vertical, 4)
                .onAppear { if enteringAnother { focused = .first } }
                .onChange(of: draft.name) { draft.error = nil }
                .onChange(of: draft.error) { _, error in
                    if let error { AccessibilityNotification.Announcement(error).post() }
                }
            } else {
                Button("Add another child") { enteringAnother = true }
                    .frame(minHeight: 44)
            }
        }
    }
}

struct SetupFlow: View {
    @Environment(AppStore.self) private var store
    @Environment(ConfirmationPresenter.self) private var confirmations
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("setup.step") private var step = 1
    @AppStorage("setup.invitingCoParent") private var invitingCoParent = false
    @AppStorage("setup.returnToInvitation") private var returnToInvitation = false
    @AppStorage("setup.finished") private var finished = false
    @AppStorage("setup.deferred") private var deferred = 0
    @AppStorage("setup.directScheduleSave") private var directScheduleSave = false
    let childDraft: ChildSetupDraft
    let onFinish: () -> Void
    @AppStorage("setup.familyAccountOpen") private var familyForm = false
    @State private var askedForLocalName = false
    @State private var addingLocalName = false

    // Step 0 was the welcome screen in older installations.
    private var isChildren: Bool { step <= 1 && !invitingCoParent }
    private var isInvite: Bool { step <= 1 && invitingCoParent }
    private var needsFamily: Bool { store.signedIn && store.familyID == nil }
    private var canInvite: Bool { !store.signedIn && store.role == "parent" && store.coParentID == nil }
    private var pageID: Int { isInvite ? 4 : max(1, step) }

    var body: some View {
        Group {
            if step == 2 || (isInvite && store.signedIn && !returnToInvitation && !store.children.isEmpty) {
                CustodySetupScreen(onSaved: { _, notice in finishStep(skipped: false, savedSchedule: notice) }, onBack: goBack,
                                   onSkip: { finishStep(skipped: true) })
                    .onAppear {
                        if !askedForLocalName, !store.signedIn, !store.children.isEmpty, store.needsCustodyName(for: store.accountID) {
                            askedForLocalName = true
                            addingLocalName = true
                        }
                    }
                    .accessibilityHidden(addingLocalName)
                    .sheet(isPresented: $addingLocalName) {
                        CustodyParentNameSheet(parentID: store.accountID)
                    }
            } else if isChildren {
                ChildSetupScreen(draft: childDraft,
                                 onContinue: { if isChildren { finishStep(skipped: false) } },
                                 onSkip: skipChildren)
            } else if isInvite && (!store.signedIn || returnToInvitation) {
                NavigationStack {
                    CoParentInviteForm(onComplete: { finishStep(skipped: false) },
                                       onConnect: { familyForm = true },
                                       completionTitle: "Continue setup",
                                       onBack: goBack, onSkip: { finishStep(skipped: true) })
                }
            } else {
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 22) {
                            Text("Appearance")
                                .font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            AppearanceControls()
                            if typeSize.isAccessibilitySize { actions }
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 16)
                    }
                    .id(pageID)
                    .scrollDismissesKeyboard(.interactively)
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        if !typeSize.isAccessibilitySize {
                            actions.padding(.horizontal, 24).padding(.vertical, 4).background(.background)
                                .confirmationActionBar()
                        }
                    }
                    .toolbar {
                        if store.role == "parent" && !needsFamily {
                            if #available(iOS 26, *) { backButton.sharedBackgroundVisibility(.hidden) }
                            else { backButton }
                        }
                    }
                }
            }
        }
        .invitationConnection(isPresented: $familyForm)
        .onChange(of: store.role, initial: true) { _, role in
            if !familyForm && (role == "viewer" || role == "contributor") { step = 3; invitingCoParent = false }
        }
        .onAppear {
            // A previous release left the signed-in organizer on the contact page.
            if isInvite, store.signedIn, !returnToInvitation {
                invitingCoParent = false
                step = store.children.isEmpty ? 1 : 2
            }
            resumeAfterLegacySave()
        }
        .onChange(of: store.children.map(\.id)) { resumeAfterLegacySave() }
        .onChange(of: store.online) { resumeAfterLegacySave() }
    }

    private func skipChildren() {
        guard isChildren else { return }
        if needsFamily {
            deferred |= 1 << pageID
            step = 3
        } else {
            finishStep(skipped: true)
        }
    }

    /// Earlier versions kept step 2 selected while displaying the saved-calendar confirmation.
    private func resumeAfterLegacySave() {
        guard !directScheduleSave else { return }
        guard step == 2, store.role == "parent" else { directScheduleSave = true; return }
        let scope = store.calendarDraftScope
        if CalendarDraftVault.hasCustodySetup(for: scope) { directScheduleSave = true; return }
        guard !store.children.isEmpty, let applied = try? CalendarDraftVault.applied(for: scope) else { return }
        let shared = store.records.compactMap { record -> String? in
            guard record.kind == "proposal", record.payload["type"] == "cycle",
                  ["approved", "pending"].contains(record.payload["status"]) else { return nil }
            return record.payload["child"]
        }
        let covered = Set(shared).union(applied.keys)
        if covered.contains("") || store.children.allSatisfy({ covered.contains($0.id) }) {
            finishStep(skipped: false)
        } else if !store.signedIn || store.online {
            directScheduleSave = true
        }
    }

    private var actions: some View {
        VStack(spacing: 4) {
            Button(store.signedIn && store.familyID != nil ? "Finish setup" : "Open TheirWeek") { finishStep(skipped: false) }
                .buttonStyle(PrimaryAction())
            Button("Skip for now") {
                finishStep(skipped: true)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
        }
    }

    private var backButton: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button("Back", action: goBack)
                .foregroundStyle(.primary)
        }
    }

    private func goBack() {
        directScheduleSave = true
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            if isInvite {
                returnToInvitation = false
                invitingCoParent = false
            }
            else {
                step = max(1, step - 1)
                if step == 1 { invitingCoParent = canInvite }
            }
        }
    }

    private func finishStep(skipped: Bool, savedSchedule: CustodySaveNotice? = nil) {
        directScheduleSave = true
        if isInvite { returnToInvitation = false }
        if let savedSchedule, savedSchedule.scope == store.calendarDraftScope, store.coParentID == nil,
           let plans = store.organizerCalendarMembership?.organizerPlans, !store.children.isEmpty,
           store.children.allSatisfy({ plans[$0.id] != nil }) {
            store.organizerOffer?.scheduleSaved()
        } else if step == 2 && skipped {
            store.organizerOffer?.skipSchedule()
        }
        let key = 1 << pageID
        if skipped { deferred |= key } else { deferred &= ~key }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2), completionCriteria: .removed) {
            if isChildren && canInvite {
                step = 1
                invitingCoParent = true
            } else if step >= 3 {
                store.organizerOffer?.complete()
                onFinish()
                finished = true
            } else {
                invitingCoParent = false
                step = max(1, step) + 1
            }
        } completion: {
            if let savedSchedule, step == 3, savedSchedule.scope == store.calendarDraftScope {
                confirmations.show(savedSchedule.confirmation)
            }
        }
    }
}

