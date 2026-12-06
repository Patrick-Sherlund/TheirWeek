import SwiftUI
import AuthenticationServices
import CryptoKit
import Security

struct AppleDeletionConfirmation: View {
    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    let onDelete: () -> Void
    @State private var nonce = ""
    @State private var busy = false
    var body: some View {
        SignInWithAppleButton(.signIn) { request in
            nonce = UUID().uuidString + UUID().uuidString
            request.nonce = SHA256.hash(data:Data(nonce.utf8)).map { String(format:"%02x",$0) }.joined()
        } onCompletion: { result in
            switch result {
            case .success(let authorization):
                guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                      let token = credential.identityToken.flatMap({ String(data:$0,encoding:.utf8) }),
                      let code = credential.authorizationCode.flatMap({ String(data:$0,encoding:.utf8) }) else {
                    store.message = "Apple could not verify this sign-in. Try again."
                    return
                }
                busy = true
                Task {
                    defer { busy = false }
                    do {
                        guard let backend = store.backend else { throw WeekError("Reconnect to verify your account.") }
                        let session = try await backend.appleSession(token: token, nonce: nonce, code: code, expectedUser: store.accountID)
                        try await store.deleteAfterReauthentication(session)
                        onDelete()
                    }
                    catch { store.message = error.localizedDescription }
                }
            case .failure(let error):
                if (error as? ASAuthorizationError)?.code != .canceled { store.message = error.localizedDescription }
            }
        }.signInWithAppleButtonStyle(scheme == .dark ? .white : .black)
            .frame(height:48).clipShape(RoundedRectangle(cornerRadius:12)).disabled(busy)
    }
}

struct OrganizerAccessSection: View {
    @Environment(AppStore.self) private var store

    private var explanation: String {
        switch store.organizerSetupStatus {
        case .requiresEnrollment:
            return "Ask the pilot coordinator to enroll this account as an organizer, then check access again."
        case .creationLimited:
            return "This account recently created a family. You can create another after 30 days."
        case .invitationPending:
            return "Open your family invitation link or enter its code to review and join that family."
        default:
            return "Couldn’t verify organizer access. Check your connection and try again."
        }
    }

    var body: some View {
        Section {
            Text(explanation)
            Button("Check access again") {
                Task { await store.recheckOrganizerAccess() }
            }
            .accessibilityIdentifier("organizer-check-access")
        }
    }
}

struct FamilyAccountScreen: View {
    private enum InputField { case invitationCode }
    private struct InvitationPreview: Decodable {
        enum Kind: String, Decodable { case direct, request }
        let kind: Kind
        let familyID: String?
        let familyName: String?
        enum CodingKeys: String, CodingKey { case kind, familyID = "family_id", familyName = "family_name" }
    }

    @Environment(AppStore.self) private var store
    @Environment(\.isOnModalSheet) private var isOnModalSheet
    @AppStorage("setup.finished") private var setupFinished = false
    @State private var code = ""
    @State private var inviteRole = "viewer"
    @State private var issued = ""
    @State private var requests: [JoinRequest] = []
    @State private var busy = false
    @State private var removal: FamilyMember?
    @State private var confirmLeave = false
    @State private var moreFamilies = false
    @State private var checkedCode: String?
    @State private var preview: InvitationPreview?
    @State private var invitationError: String?
    @State private var hasDeviceRecords = false
    @State private var presentingCalendarInvite = false
    @FocusState private var focused: InputField?
    private let connectingForInvitation: Bool
    private let fromSettings: Bool
    private let incomingInvitation: Bool
    private let joiningByCode: Bool
    private let onJoined: (() -> Void)?

    init(connectingForInvitation: Bool = false, fromSettings: Bool = false,
         incomingInvitation: Bool = false, joiningByCode: Bool = false, onJoined: (() -> Void)? = nil) {
        self.fromSettings = fromSettings
        self.connectingForInvitation = connectingForInvitation
        self.incomingInvitation = incomingInvitation
        self.joiningByCode = joiningByCode
        self.onJoined = onJoined
    }

    private var parentName: PersonNameInput? {
        guard case .ready(let name) = store.parentProfile else { return nil }
        return name
    }

    private var navigationTitle: String {
        if incomingInvitation { return "Family invitation" }
        if joiningByCode { return "Join with a code" }
        return "Family"
    }

    private var rows: some View {
        Group {
            if !store.signedIn {
                if store.offersAccountSignIn {
                    if incomingInvitation { Text("Sign in with the account this invitation was sent to.") }
                    ContextualAccountSignIn()
                    if !incomingInvitation { RequestInviteLink() }
                } else { Text("Family sharing needs a connected service. Local entries stay on this iPhone.") }
                if !incomingInvitation && !connectingForInvitation { coParentInvitationLink }
            } else if incomingInvitation || joiningByCode {
                joinFields
            } else if let family = store.familyID {
                Section(store.members.first?.familyName ?? "Family") {
                    if store.memberships.count > 1 {
                        Picker("Active family",selection:Binding(get:{family},set:{ id in Task { await store.chooseFamily(id) } })) {
                            ForEach(store.memberships,id:\.familyID) { Text($0.familyName).tag($0.familyID) }
                        }
                    }
                    ForEach(store.members) { member in
                        HStack {
                            FamilyMemberLabel(member: member)
                            Spacer()
                            if store.role == "parent" && member.role != "parent" {
                                Button(role: .destructive) { removal = member } label: {
                                    Text("Remove").frame(minHeight: 44)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Remove " + member.pickerName(in: store.members))
                            }
                        }
                    }
                }
                if store.role == "parent" {
                    if fromSettings, let savedZone = store.memberships.first(where: { $0.familyID == family })?.zone ?? store.members.first?.zone {
                        NavigationLink {
                            FamilyCalendarTimeZoneScreen(zone: savedZone, family: family, account: store.accountID)
                        } label: {
                            LabeledContent("Calendar time zone", value: savedZone)
                        }
                        .accessibilityIdentifier("family-calendar-time-zone")
                    }
                    if fromSettings && hasDeviceRecords { DeviceCalendarReviewLink() }
                    if !connectingForInvitation && (store.coParentID == nil || store.coParentInviteBook.current(store.coParentInviteScope)?.emailReceipt != nil) { coParentInvitationLink }
                    Section("Invite someone") {
                        Picker("Access",selection:$inviteRole) {
                            Text("Viewer").tag("viewer")
                            Text("Story contributor").tag("contributor")
                        }
                        if issued.isEmpty {
                            Button("Create invitation") {
                                run {
                                    let value = try JSONDecoder().decode(String.self,from:await store.rpc("issue_invite",["p_family_id":family,"p_role":inviteRole]))
                                    guard store.familyID == family else { return }
                                    issued = value
                                    await reloadRequests()
                                }
                            }
                            .buttonStyle(PrimaryAction(.compact))
                        } else {
                            Text(issued).font(.title3.monospaced()).textSelection(.enabled)
                            ShareLink(item:"Join the family on TheirWeek. Open theirweek://join?code="+issued+" or enter code "+issued+".")
                                .buttonStyle(PrimaryAction(.compact))
                        }
                    }
                    let open = requests.filter { $0.status == "open" }
                    if !open.isEmpty {
                        Section("Open invitations") {
                            ForEach(open) { request in
                                HStack {
                                    Text((request.role ?? "Guest").capitalized)
                                    Spacer()
                                    Button("Cancel",role:.destructive) { decide(request,false) }
                                }
                            }
                        }
                    }
                    ForEach(requests.filter { $0.status == "pending" || $0.status == "claimed" }) { request in
                        Section(PersonNameInput.givenName(firstName: request.firstName, legacyName: request.displayName) ?? "Join request") {
                            if let phrase = request.phrase {
                                LabeledContent("Matching phrase",value:phrase)
                                if request.role == "parent" { Text("Compare this phrase with the co-parent before approving.").font(.footnote) }
                            }
                            HStack {
                                Button("Decline",role:.destructive) { decide(request,false) }
                                Spacer()
                                Button("Approve") { decide(request,true) }
                                    .buttonStyle(PrimaryAction(.compact))
                            }.buttonStyle(.borderless)
                        }
                    }
                }
                DisclosureGroup("Join another family", isExpanded: $moreFamilies) { joinFields }
                Button("Leave family",role:.destructive) { confirmLeave = true }
            } else {
                if let latest = store.pendingJoinRequest {
                    Section("Waiting for approval") {
                        if let phrase = latest.phrase { LabeledContent("Matching phrase",value:phrase) }
                        Button("Check status") { run { await store.refresh() } }
                    }
                } else {
                    if !connectingForInvitation { joinFields }
                    if store.organizerSetupStatus == .eligible {
                        Button(connectingForInvitation ? "Continue to invitation" : "Create family calendar") {
                            run { _ = try await store.ensureOnboardingFamily() }
                        }
                        .buttonStyle(PrimaryAction())
                        .disabled(parentName == nil)
                    } else {
                        OrganizerAccessSection()
                    }
                }
            }
        }
        .listRowBackground(isOnModalSheet ? ModalSheetColors.card : nil)
    }

    var body: some View {
        Form { rows }
        .navigationTitle(navigationTitle).disabled(busy)
        .toolbar {
            if incomingInvitation {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { store.forgetInvite() }.disabled(busy)
                }
            }
        }
        .interactiveDismissDisabled(busy && incomingInvitation)
        .modalSheetBackdrop(isActive: incomingInvitation) {
            if !busy { store.forgetInvite() }
        }
        .task(id: invitationLookup) { await checkInvitation() }
        .task(id: store.deviceReviewScope) {
            guard fromSettings, store.deviceReviewScope != nil else { hasDeviceRecords = false; return }
            do { hasDeviceRecords = try store.deviceCalendarReview() != nil }
            catch { hasDeviceRecords = true } // The row lets the parent retry after unlocking protected storage.
        }
        .requestFeedbackSheet(isPresented: $presentingCalendarInvite) {
            CalendarInvitationSheet(isSetupCompletion: false)
        }
        .onChange(of: store.coParentInviteScope) { presentingCalendarInvite = false }
        .onChange(of:inviteRole) { _,_ in issued = "" }
        .task(id:store.familyID) {
            issued = ""
            requests = []
            if incomingInvitation {
                code = store.pendingCode
            }
            moreFamilies = !code.isEmpty
            guard !incomingInvitation else { return }
            await reloadRequests()
            if !connectingForInvitation, store.role == "parent", store.familyID != nil {
                try? await store.refreshCoParentInvitation(in: store.coParentInviteScope)
            }
        }
        .onChange(of:store.pendingCode) { _,value in
            guard incomingInvitation else { return }
            code = value
        }
        .onChange(of: store.lastChecked) { _, _ in
            if !incomingInvitation {
                Task {
                    await reloadRequests()
                    if fromSettings, store.role == "parent", store.familyID != nil {
                        try? await store.refreshCoParentInvitation(in: store.coParentInviteScope)
                    }
                }
            }
        }
        .refreshable { await store.refresh(); await reloadRequests() }
        .confirmationDialog("Remove this guest?",isPresented:Binding(get:{removal != nil},set:{if !$0 { removal = nil }})) {
            if let member = removal, let family = store.familyID {
                Button("Remove "+member.pickerName(in: store.members),role:.destructive) { run { _ = try await store.rpc("revoke_member",["p_family_id":family,"p_user_id":member.id]); await store.refresh() } }
            }
        }
        .confirmationDialog("Leave this family?",isPresented:$confirmLeave) {
            Button("Leave family",role:.destructive) { run {
                if let family = store.familyID { _ = try await store.rpc("leave_family",["p_family_id":family]); await store.refresh() }
            } }
        }
    }
    @ViewBuilder private var coParentInvitationLink: some View {
        if store.familyID != nil {
            if let receipt = store.coParentInviteBook.current(store.coParentInviteScope)?.emailReceipt,
               let status = receipt.familySettingsStatus {
                NavigationLink {
                    CoParentInvitationPage(managingInvitation: true)
                } label: {
                    LabeledContent("Co-parent invitation", value: status)
                }
                .accessibilityIdentifier("family-invitation-status")
            } else if store.coParentID == nil {
                if requests.contains(where: { $0.role == "parent" && ["open", "pending", "claimed"].contains($0.status) }) {
                    LabeledContent("Co-parent invitation", value: "Pending acceptance")
                } else {
                    Button("Invite a co-parent") { presentingCalendarInvite = true }
                }
            }
        } else if fromSettings {
            NavigationLink("Add a co-parent", value: FamilySettingsRoute.coParent)
        } else {
            NavigationLink("Add a co-parent") { CoParentInvitationPage() }
        }
    }
    private var normalizedCode: String { (incomingInvitation ? store.pendingCode : code).trimmed.uppercased() }

    private struct InvitationLookup: Equatable {
        let code: String
        let account: String?
    }

    private var invitationLookup: InvitationLookup {
        InvitationLookup(code: normalizedCode, account: store.signedIn ? store.accountID : nil)
    }
    private var verifiedPreview: InvitationPreview? { checkedCode == normalizedCode ? preview : nil }

    @ViewBuilder private var joinFields: some View {
        Group {
            if !incomingInvitation || !store.offersAccountSignIn || verifiedPreview?.kind == .request {
                if incomingInvitation {
                    LabeledContent("Invitation code", value: normalizedCode)
                } else {
                    WeekInput("Invitation code", focus: $focused, equals: .invitationCode) {
                        TextField("", text: $code)
                            .accessibilityIdentifier("familyInvitationCode")
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .focused($focused, equals: .invitationCode)
                            .submitLabel(.done)
                            .onSubmit { focused = nil }
                    }
                }
            }
            if let invitation = verifiedPreview, invitation.kind == .direct, let family = invitation.familyName {
                Text("Join \(family) as a co-parent.")
            }
            if checkedCode == normalizedCode, let invitationError {
                Text(invitationError).foregroundStyle(.secondary)
                if preview == nil {
                    Button("Check invitation again") { run { await checkInvitation() } }
                }
            }
            if incomingInvitation && store.offersAccountSignIn && checkedCode != normalizedCode {
                ProgressView("Checking invitation")
            } else if !incomingInvitation || verifiedPreview != nil || !store.offersAccountSignIn {
                let isDirect = verifiedPreview?.kind == .direct
                Button(isDirect ? "Join family" : "Request to join") {
                    run { await joinFamily() }
                }
                .buttonStyle(PrimaryAction())
                .accessibilityIdentifier(isDirect ? "join-family-submit" : "Request to join")
                .disabled(normalizedCode.count != 12 || (verifiedPreview == nil && store.offersAccountSignIn)
                          || parentName == nil)
            }
            if !incomingInvitation { RequestInviteLink() }
        }
    }

    private func checkInvitation() async {
        let lookup = invitationLookup
        let candidate = lookup.code
        checkedCode = nil
        preview = nil
        invitationError = nil
        guard candidate.count == 12, lookup.account != nil, store.offersAccountSignIn else { return }
        do {
            let data = try await store.rpc("preview_family_invitation", ["p_code": candidate])
            try Task.checkCancellation()
            guard invitationLookup == lookup else { return }
            preview = data.isEmpty ? nil : try JSONDecoder().decode(InvitationPreview?.self, from: data)
            if preview == nil {
                invitationError = "This invitation is unavailable for this account. Check the signed-in account or ask for a new invitation."
            }
        } catch {
            guard !Task.isCancelled, invitationLookup == lookup else { return }
            invitationError = "Couldn’t check this invitation. Check the connection and try again."
        }
        checkedCode = candidate
    }

    private func joinFamily() async {
        let candidate = normalizedCode
        let invitation = verifiedPreview
        let user = store.accountID
        guard let name = parentName else { return }
        do {
            let result = try await store.rpc("claim_invite", ["p_code": candidate,
                                                             "p_first_name": name.firstName,
                                                             "p_last_name": name.lastName])
            guard store.accountID == user else { return }
            guard !result.isEmpty, let request = try JSONDecoder().decode(JoinRequest?.self, from: result) else {
                throw WeekError("This invitation is unavailable for this account. Ask for a new invitation.")
            }
            switch (invitation?.kind, request.status) {
            case (.direct, "approved"):
                guard let family = request.familyID, family == invitation?.familyID, let membershipID = request.memberID else {
                    throw WeekError("Couldn’t confirm the joined family. Try again.")
                }
                try await store.openJoinedFamily(family, membershipID: membershipID, for: user)
                setupFinished = true
            case (.request, "pending"):
                await store.refresh()
                guard store.accountID == user else { return }
                if store.familyID != nil, let phrase = request.phrase {
                    store.message = "Waiting for approval. The matching phrase is " + phrase + "."
                }
            default:
                throw WeekError("Couldn’t confirm this invitation. Check its status and try again.")
            }
            if incomingInvitation && store.pendingCode != candidate { return }
            if store.pendingCode == candidate { store.forgetInvite() }
            code = ""
            moreFamilies = false
            if request.status == "approved" { onJoined?() }
        } catch {
            guard store.accountID == user, normalizedCode == candidate else { return }
            invitationError = error.localizedDescription
            checkedCode = candidate
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task { defer { busy = false }; do { try await action() } catch { store.message = error.localizedDescription } }
    }
    private func decide(_ request: JoinRequest,_ approve: Bool) {
        run {
            _ = try await store.rpc("decide_invite",["p_id":request.id,"p_approve":approve])
            issued = ""
            await store.refresh()
            await reloadRequests()
        }
    }
    private func reloadRequests() async {
        guard store.role == "parent", let id = store.familyID else { requests = []; return }
        guard store.online, store.backend != nil else { return }
        do {
            let result = try JSONDecoder().decode([JoinRequest].self,from:await store.rpc("list_invites",["p_family_id":id]))
            if store.familyID == id { requests = result }
        }
        catch { store.message = error.localizedDescription }
    }
}

struct RequestInviteLink: View {
    var body: some View {
        ShareLink(item:"Please send a family invitation code for TheirWeek.") { Text("Ask for a code") }
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in:.whitespacesAndNewlines) }
}

enum FamilySettingsRoute: Hashable {
    case settings, family, coParent
}

struct CoParentInvitationPage: View {
    @Environment(\.dismiss) private var dismiss
    var startConnection: (() -> Void)? = nil
    var managingInvitation = false
    @State private var connecting = false

    var body: some View {
        let surface = Color(uiColor: .systemGroupedBackground)
        CoParentInviteForm(onComplete: { dismiss() },
                           onConnect: startConnection ?? { connecting = true },
                           completionTitle: "Done", managingInvitation: managingInvitation)
            .backgroundStyle(surface)
            .background(surface)
            .invitationConnection(isPresented: $connecting)
    }
}

extension View {
    func invitationConnection(isPresented: Binding<Bool>, onReady: (() -> Void)? = nil) -> some View {
        modifier(InvitationConnectionPresentation(isPresented: isPresented, onReady: onReady))
    }
}

private struct InvitationConnectionPresentation: ViewModifier {
    @Environment(AppStore.self) private var store
    @Binding var isPresented: Bool
    let onReady: (() -> Void)?

    private var hasOneReadyFamily: Bool {
        store.signedIn && store.online && store.role == "parent" &&
        store.memberships.count == 1 && store.familyID != nil
    }

    func body(content: Content) -> some View {
        let showingAccount = Binding(get: { isPresented && !hasOneReadyFamily }, set: { open in
            if !open && isPresented && !hasOneReadyFamily { cancel() }
        })
        content
            .accessibilityHidden(showingAccount.wrappedValue)
            .sheet(isPresented: showingAccount) {
                InvitationConnectionSheet(onCancel: cancel, onReady: finish)
            }
            .onChange(of: isPresented && hasOneReadyFamily, initial: true) { _, ready in
                guard ready else { return }
                do {
                    _ = try store.coParentInviteBook.completeSignIn(in: store.coParentInviteScope)
                    finish()
                } catch { store.message = error.localizedDescription }
            }
    }

    private func finish() {
        isPresented = false
        onReady?()
    }

    private func cancel() {
        store.cancelAccountAuthorization()
        do { try store.coParentInviteBook.cancelSignInHandoff(in: store.coParentInviteScope) }
        catch { store.message = error.localizedDescription }
        isPresented = false
    }
}

private struct InvitationConnectionSheet: View {
    @Environment(AppStore.self) private var store
    var onCancel: () -> Void
    var onReady: () -> Void
    @State private var choosing = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Group {
                if store.memberships.count > 1 || store.memberships.contains(where: { $0.role != "parent" }) {
                    let families = store.memberships.filter { $0.role == "parent" }
                    List {
                        if families.isEmpty {
                            Text("Parent access is required to invite a co-parent.")
                                .listRowBackground(ModalSheetColors.card)
                        }
                        ForEach(families, id: \.familyID) { membership in
                            Button(membership.familyName) {
                                choosing = true
                                Task {
                                    defer { choosing = false }
                                    await store.chooseFamily(membership.familyID)
                                    finish(familyID: membership.familyID)
                                }
                            }
                        }
                        .listRowBackground(ModalSheetColors.card)
                    }
                    .disabled(choosing)
                    .navigationTitle("Choose a family")
                } else {
                    FamilyAccountScreen(connectingForInvitation: true)
                }
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: onCancel) } }
        }
        .modalSheetSurface()
        .modalSheetBackdrop(onDismiss: onCancel)
        .task(id: store.coParentInviteScope.key + (store.online ? "/online" : "/offline")) {
            guard store.signedIn else { return }
            do {
                _ = try store.coParentInviteBook.completeSignIn(in: .init(account: store.accountID, family: nil))
            } catch { errorMessage = error.localizedDescription }
        }
        .alert("Family invitation", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK") { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }

    private func finish(familyID: String) {
        guard store.online, store.familyID == familyID, store.role == "parent" else {
            errorMessage = "Select a family with an active parent membership to send this invitation."
            return
        }
        do {
            _ = try store.coParentInviteBook.completeSignIn(in: store.coParentInviteScope)
            onReady()
        } catch { errorMessage = error.localizedDescription }
    }
}

struct FamilyMemberLabel: View {
    let member: FamilyMember
    @Environment(AppStore.self) private var store

    var body: some View {
        CaregiverAvatarRow(personID: member.id, name: member.displayName, size: .primary) {
            VStack(alignment: .leading, spacing: 3) {
                Text(member.pickerName(in: store.members))
                Text(member.role.capitalized).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }
}
