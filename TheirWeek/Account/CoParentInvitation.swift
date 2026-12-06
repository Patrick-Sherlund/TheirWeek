import Foundation
import Observation

// Keep both stored channel values readable for contacts saved by earlier releases.
enum InvitationChannel: String, Codable {
    case email, text
}

struct CoParentContact: Codable, Equatable {
    enum Field: Hashable, CaseIterable { case first, last, destination }

    var firstName = ""
    var lastName = ""
    var channel = InvitationChannel.email
    var destination = ""

    var displayName: String {
        [firstName.trimmed, lastName.trimmed].filter { !$0.isEmpty }.joined(separator: " ")
    }

    var emailOnly: Self {
        guard channel == .text else { return self }
        return Self(firstName: firstName, lastName: lastName)
    }

    var normalized: Self {
        Self(firstName: firstName.trimmed, lastName: lastName.trimmed, destination: emailOnly.destination.trimmed)
    }

    /// Calendar ownership can already have a meaningful caregiver name on this iPhone.
    /// Keep it when an email-only receipt changes the invitation's delivery state.
    func retainingName(from saved: Self?) -> Self {
        guard displayName.isEmpty, let saved, !saved.displayName.isEmpty else { return self }
        var result = self
        result.firstName = saved.firstName
        result.lastName = saved.lastName
        return result
    }

    var firstInvalidField: Field? { Field.allCases.first { issue(for: $0) != nil } }
    var valid: Bool { firstInvalidField == nil }

    func value(for field: Field) -> String {
        switch field {
        case .first: firstName
        case .last: lastName
        case .destination: destination
        }
    }

    func issue(for field: Field) -> String? {
        let input = value(for: field).trimmed
        if field == .destination {
            guard channel == .email, !input.isEmpty else { return "Enter an email address." }
            let parts = input.split(separator: "@", omittingEmptySubsequences: false)
            guard parts.count == 2 else { return "Enter one email address with an @ sign." }
            let local = parts[0]
            guard !local.isEmpty else { return "Enter the part of the email address before @." }
            let atoms = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789!#$%&'*+-/=?^_`{|}~")
            guard input.utf8.count <= 254, local.utf8.count <= 64,
                  local.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
                      !$0.isEmpty && $0.unicodeScalars.allSatisfy(atoms.contains)
                  }) else { return "Check the part of the email address before @." }

            let domain = parts[1].split(separator: ".", omittingEmptySubsequences: false)
            let domainCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-")
            guard domain.count >= 2, domain.allSatisfy({
                (1...63).contains($0.utf8.count) && !$0.hasPrefix("-") && !$0.hasSuffix("-") &&
                    $0.unicodeScalars.allSatisfy(domainCharacters.contains)
            }) else { return "Complete the email address after @." }
            return nil
        }

        guard !input.isEmpty else { return field == .first ? "Enter a first name." : "Enter a last name." }
        guard !input.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            return "Enter the name on one line."
        }
        let length = field == .first ? input.unicodeScalars.count : displayName.unicodeScalars.count
        return length > 100 ? "Use 100 characters or fewer for the full name." : nil
    }
}

struct ParentInviteReceipt: Codable, Equatable {
    let id: UUID
    let code: String
    let expiresAt: Date
    enum CodingKeys: String, CodingKey { case id, code, expiresAt = "expires_at" }
}

struct CoParentEmailReceipt: Codable, Equatable {
    enum Status: String, Codable {
        case sent, claimed, joined, expired, cancelled
        case needsVerification = "needs_verification"
    }

    let id: UUID
    let requestID: UUID
    let firstName: String
    let lastName: String
    let email: String
    let expiresAt: Date
    let status: Status
    var acceptedMemberID: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, requestID = "request_id", firstName = "first_name", lastName = "last_name", email, expiresAt = "expires_at", status
        case acceptedMemberID = "accepted_member_id"
    }

    var contact: CoParentContact {
        CoParentContact(firstName: firstName, lastName: lastName, channel: .email, destination: email)
    }
}

struct CoParentInviteDraft: Codable, Equatable {
    var contact: CoParentContact
    var requestID = UUID()
    var attemptedAt: Date?
    var receipt: ParentInviteReceipt? // Previously issued link, including links shared by text.
    var emailReceipt: CoParentEmailReceipt?
    var editingContact: CoParentContact?
    var signInContact: CoParentContact?

    func preparing(_ updated: CoParentContact, now: Date = .now) -> Self {
        let expired = emailReceipt.map { $0.status == .expired || $0.status == .cancelled }
            ?? receipt.map { $0.expiresAt <= now } ?? false
        // A lost response can outlive the provider's replay window. Only the server
        // knows whether it sent that attempt, so an unchanged retry keeps its ID.
        let addingEmailToIssuedLink = contact.channel == .text && updated.channel == .email &&
            receipt != nil && emailReceipt == nil && contact.firstName.trimmed == updated.firstName.trimmed &&
            contact.lastName.trimmed == updated.lastName.trimmed
        let sameContact = contact == updated || (contact.channel == .email && contact.normalized == updated)
        guard !expired, sameContact || addingEmailToIssuedLink else { return CoParentInviteDraft(contact: updated) }
        var next = self
        next.contact = updated
        next.editingContact = nil
        return next
    }
}

struct CoParentInviteScope: Equatable {
    var account: String?
    var family: String?
    var key: String { account.map { $0 + "/" + (family ?? "unassigned") } ?? "device" }
}

@MainActor @Observable final class CoParentInviteBook {
    private static let storageKey = "co-parent-invitations-v1"
    @ObservationIgnored private let storage: SnapshotStore?
    private var drafts: [String:CoParentInviteDraft] = [:]
    @ObservationIgnored private var sendingScopes: Set<String> = []
    @ObservationIgnored fileprivate var latestStatusRead: UUID?
    init(storage: SnapshotStore?) {
        self.storage = storage
        if let saved = try? storage?.load(Self.storageKey, as: [String:CoParentInviteDraft].self) { drafts = saved }
    }
    func current(_ scope: CoParentInviteScope) -> CoParentInviteDraft? { drafts[scope.key] }

    func savedContact(in scope: CoParentInviteScope) throws -> CoParentContact? {
        guard let storage else { throw WeekError("Unlock this iPhone to review its saved contact.") }
        let saved = try storage.load(Self.storageKey, as: [String:CoParentInviteDraft].self)?[scope.key]
        return saved?.editingContact ?? saved?.signInContact ?? saved?.contact
    }

    fileprivate func beginSending(in scope: CoParentInviteScope) -> Bool {
        latestStatusRead = nil
        return sendingScopes.insert(scope.key).inserted
    }
    fileprivate func finishSending(in scope: CoParentInviteScope) {
        sendingScopes.remove(scope.key)
    }
    fileprivate func beginStatusRead(in scope: CoParentInviteScope) -> UUID? {
        guard !sendingScopes.contains(scope.key) else { return nil }
        let id = UUID()
        latestStatusRead = id
        return id
    }

    func stageForSignIn(_ contact: CoParentContact, from scope: CoParentInviteScope) throws {
        try change { all in
            var draft = all[scope.key] ?? CoParentInviteDraft(contact: contact)
            draft.editingContact = contact
            draft.signInContact = contact
            all[scope.key] = draft
        }
    }

    private func signInSource(for scope: CoParentInviteScope) -> String? {
        // Signed-out installations can have a staged invitation from an older build.
        // A different parent's sign-in must not claim that contact.
        guard scope.account != nil || DevelopmentFixture.run != nil else { return nil }
        if drafts[scope.key]?.signInContact != nil { return scope.key }
        if let account = scope.account {
            let unassigned = CoParentInviteScope(account: account, family: nil).key
            if drafts[unassigned]?.signInContact != nil { return unassigned }
            if DevelopmentFixture.run != nil, drafts["device"]?.signInContact != nil { return "device" }
        }
        return nil
    }

    func hasSignInHandoff(for scope: CoParentInviteScope) -> Bool {
        signInSource(for: scope) != nil
    }

    @discardableResult
    func completeSignIn(in scope: CoParentInviteScope) throws -> CoParentContact? {
        guard scope.account != nil, let source = signInSource(for: scope),
              let contact = drafts[source]?.signInContact else { return nil }
        if source == scope.key, scope.family == nil { return contact }
        try change { all in
            all[source]?.signInContact = nil
            var target = all[scope.key] ?? CoParentInviteDraft(contact: contact)
            target.editingContact = contact
            // Hold the explicit intent in this account until a family is selected.
            target.signInContact = scope.family == nil ? contact : nil
            all[scope.key] = target
        }
        return contact
    }

    func cancelSignInHandoff(in scope: CoParentInviteScope) throws {
        guard let source = signInSource(for: scope) else { return }
        try change { $0[source]?.signInContact = nil }
    }

    private func importKey(_ scope: CoParentInviteScope) -> String? {
        guard scope.account != nil, drafts[scope.key] == nil else { return nil }
        let unassigned = CoParentInviteScope(account: scope.account, family: nil).key
        if scope.family != nil, drafts[unassigned] != nil { return unassigned }
        return nil
    }
    func canImport(_ scope: CoParentInviteScope) -> Bool { importKey(scope) != nil }

    private func change(_ perform: (inout [String:CoParentInviteDraft]) -> Void) throws {
        guard let storage else { throw WeekError("Contact storage is unavailable. Unlock the iPhone and try again.") }
        // Re-read protected data before a write, including after device unlock.
        var next = try storage.load(Self.storageKey, as: [String:CoParentInviteDraft].self) ?? [:]
        perform(&next)
        try storage.save(next, for: Self.storageKey)
        drafts = next
    }
    func save(_ draft: CoParentInviteDraft, scope: CoParentInviteScope) throws {
        try change { $0[scope.key] = draft }
    }
    func importContact(_ scope: CoParentInviteScope) throws -> CoParentInviteDraft {
        guard let key = importKey(scope), let source = drafts[key] else { throw WeekError("No saved contact is available.") }
        let imported = CoParentInviteDraft(contact: source.contact)
        try change { all in all[scope.key] = imported; all.removeValue(forKey: key) }
        return imported
    }
    func clear(account: String) throws {
        try change { $0 = $0.filter { !$0.key.hasPrefix(account + "/") } }
    }
}

extension AppStore {
    var coParentInviteScope: CoParentInviteScope { CoParentInviteScope(account: signedIn ? accountID : nil, family: familyID) }

    func canOfferSetupInvitation(in scope: CoParentInviteScope) async throws -> Bool {
        guard scope == coParentInviteScope, signedIn, role == "parent", let family = scope.family,
              coParentID == nil else { return false }
        guard online else { throw URLError(.notConnectedToInternet) }
        #if DEBUG && targetEnvironment(simulator)
        if backend == nil, simulatesAccountSignIn {
            let auth = ProcessInfo.processInfo.environment["TW_TEST_AUTH"] ?? ""
            return ["new", "new-missing-name"].contains(auth) && coParentInviteBook.current(scope)?.attemptedAt == nil
        }
        #endif
        let data = try await rpc("can_offer_setup_invitation", ["p_family_id": family])
        return try scope == coParentInviteScope && JSONDecoder().decode(Bool.self, from: data)
    }

    func sendCoParentInvitation(_ contact: CoParentContact, in scope: CoParentInviteScope) async throws -> CoParentEmailReceipt {
        guard scope == coParentInviteScope, let family = scope.family, signedIn, role == "parent", online else {
            throw WeekError("Connect to the internet to send the invitation.")
        }
        let contact = contact.normalized
        let emailOnly = contact.displayName.isEmpty
        guard contact.issue(for: .destination) == nil else { throw WeekError("Enter a valid email address.") }
        guard emailOnly || contact.valid else { throw WeekError("Complete the name and email address.") }
        // Reconcile even a send started on another iPhone before attempting delivery.
        let beforeRefresh = coParentInviteBook.current(scope)
        try await refreshCoParentInvitation(in: scope)
        guard scope == coParentInviteScope else { throw WeekError("The active family changed.") }
        guard coParentInviteBook.beginSending(in: scope) else { throw WeekError("Sending invitation.") }
        defer { coParentInviteBook.finishSending(in: scope) }

        let previous = coParentInviteBook.current(scope)
        if let existing = previous?.emailReceipt, [.sent, .claimed, .needsVerification, .joined].contains(existing.status) {
            let sameAddress = existing.email.caseInsensitiveCompare(contact.destination) == .orderedSame
            if existing.status == .sent, sameAddress, beforeRefresh?.emailReceipt == nil,
               beforeRefresh?.attemptedAt != nil,
               beforeRefresh?.contact.destination.caseInsensitiveCompare(contact.destination) == .orderedSame {
                return existing
            }
            if existing.status == .joined { throw WeekError("A co-parent has already joined this family.") }
            throw WeekError("An invitation to \(existing.email) is already pending. Review it in Family settings.")
        }
        let savedContact = contact.retainingName(from: previous?.contact)
        var draft = previous?.preparing(savedContact) ?? CoParentInviteDraft(contact: savedContact)
        guard coParentID == nil else { throw WeekError("A co-parent has already joined this family.") }
        let generation = presentationGeneration
        let isRetry = draft.attemptedAt != nil
        if !isRetry { draft.attemptedAt = .now }
        draft.editingContact = savedContact
        try coParentInviteBook.save(draft, scope: scope)

        let receipt: CoParentEmailReceipt
        if let backend {
            var parameters = ["family_id": family, "request_id": draft.requestID.uuidString, "email": contact.destination]
            if !emailOnly {
                parameters["first_name"] = contact.firstName
                parameters["last_name"] = contact.lastName
            }
            let body = try JSONEncoder().encode(parameters)
            let data = try await backend.request("/functions/v1/send-parent-invitation", method: "POST", body: body, for: scope.account)
            receipt = try JSONDecoder.familyDecoder().decode(CoParentEmailReceipt.self, from: data)
        } else {
            #if DEBUG && targetEnvironment(simulator)
            receipt = try await simulatedEmailReceipt(for: draft, family: family, isRetry: isRetry)
            #else
            throw WeekError("Connect to the shared family to send the invitation.")
            #endif
        }
        guard coParentInviteScope == scope, role == "parent", generation == presentationGeneration else {
            throw WeekError("The active family changed.")
        }
        // The server can reuse an invitation already prepared on another device.
        draft.requestID = receipt.requestID
        draft.contact = receipt.contact.retainingName(from: savedContact)
        draft.emailReceipt = receipt
        draft.editingContact = nil
        try coParentInviteBook.save(draft, scope: scope)
        if receipt.status == .expired || receipt.status == .cancelled {
            throw WeekError("This invitation is no longer active. Try again to send a new invitation.")
        }
        return receipt
    }

    func refreshCoParentInvitation(in scope: CoParentInviteScope) async throws {
        guard scope == coParentInviteScope, let family = scope.family, role == "parent", online, backend != nil,
              let read = coParentInviteBook.beginStatusRead(in: scope) else { return }
        let generation = presentationGeneration
        let before = coParentInviteBook.current(scope)
        let data = try await rpc("parent_invitation_delivery_status", ["p_family_id": family])
        struct Delivery: Decodable {
            var status: String
            var request_id: UUID
            var email: String
            var first_name: String
            var last_name: String
        }
        let delivery = try JSONDecoder().decode(Delivery?.self, from: data)
        guard coParentInviteScope == scope, role == "parent", generation == presentationGeneration,
              read == coParentInviteBook.latestStatusRead, before == coParentInviteBook.current(scope) else { return }
        guard let delivery else { return }
        if delivery.status == "unsent" {
            let contact = CoParentContact(firstName: delivery.first_name, lastName: delivery.last_name,
                                          destination: delivery.email).retainingName(from: before?.contact)
            var next = before ?? CoParentInviteDraft(contact: contact)
            next.contact = contact
            next.requestID = delivery.request_id
            next.attemptedAt = next.attemptedAt ?? .now
            next.emailReceipt = nil
            if next != before { try coParentInviteBook.save(next, scope: scope) }
            return
        }
        let receipt = try JSONDecoder.familyDecoder().decode(CoParentEmailReceipt.self, from: data)
        // Historical terminal receipts must not erase a newer request whose reply was lost.
        // An outstanding invitation for the seat, including one from another phone, is authoritative.
        if [.cancelled, .expired].contains(receipt.status),
           let before, before.requestID != receipt.requestID, before.contact != receipt.contact,
           before.attemptedAt != nil, before.emailReceipt == nil { return }
        var next = before ?? CoParentInviteDraft(contact: receipt.contact)
        if next.contact != receipt.contact, next.emailReceipt == nil, next.editingContact == nil {
            next.editingContact = next.contact.emailOnly
        }
        next.contact = receipt.contact.retainingName(from: before?.contact)
        next.requestID = receipt.requestID
        next.emailReceipt = receipt
        if before?.attemptedAt != nil, before?.emailReceipt == nil, next.editingContact == receipt.contact {
            next.editingContact = nil
        }
        if next != before { try coParentInviteBook.save(next, scope: scope) }
    }

    #if DEBUG && targetEnvironment(simulator)
    func installLegacyCoParentContactFixtureIfNeeded() {
        guard DevelopmentFixture.run != nil, ProcessInfo.processInfo.environment["TW_TEST_INVITE_PHONE"] == "1",
              coParentInviteBook.current(coParentInviteScope) == nil else { return }
        let contact = CoParentContact(firstName: "Alexis", lastName: "Sherlund", channel: .text, destination: "+13125550100")
        try? coParentInviteBook.save(CoParentInviteDraft(contact: contact), scope: coParentInviteScope)
    }

    private func simulatedEmailReceipt(for draft: CoParentInviteDraft, family: String, isRetry: Bool) async throws -> CoParentEmailReceipt {
        guard DevelopmentFixture.joinedFamily == family || simulatesAccountSignIn, let mode = ProcessInfo.processInfo.environment["TW_TEST_INVITE_DELIVERY"],
              ["success", "slow-success", "fail-once", "quota"].contains(mode) else { throw WeekError("Connect to the shared family to send the invitation.") }
        try await Task.sleep(for: .milliseconds(mode == "slow-success" ? 2500 : 400))
        if mode == "fail-once", !isRetry { throw WeekError("Email delivery is temporarily unavailable.") }
        if mode == "quota" {
            throw BackendError(status: 429, message: "The free email limit has been reached.", retryAt: .now.addingTimeInterval(86400))
        }
        return CoParentEmailReceipt(id: draft.requestID, requestID: draft.requestID, firstName: draft.contact.firstName,
                                    lastName: draft.contact.lastName, email: draft.contact.destination,
                                    expiresAt: .now.addingTimeInterval(86400), status: .sent)
    }
    #endif
}
