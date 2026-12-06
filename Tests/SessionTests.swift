import GoogleSignIn
import Lottie
import Testing
import Foundation
import UIKit
import SwiftUI
@testable import TheirWeek

private func fixtureBackend(transport: URLSession, session: AuthSession? = nil) throws -> BackendClient {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".bundle")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let info = ["CFBundleIdentifier": "app.theirweek.backend-fixture", "SupabaseHost": "auth.invalid",
                "SupabasePublishableKey": "fixture-publishable"]
    try PropertyListEncoder().encode(info).write(to: directory.appendingPathComponent("Info.plist"))
    let bundle = try #require(Bundle(url: directory))
    return try #require(BackendClient(bundle: bundle, restoredSession: session, transport: transport))
}

/// Accepts the token grant that Supabase expects. Every request is intercepted by the test session.
private final class GoogleGrantFixture: URLProtocol {
    static let supabaseUser = "57226379-db20-43b0-968f-7f08386b1f6f"

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            let stream = request.httpBodyStream ?? request.httpBody.map { InputStream(data: $0) }
            guard let stream else { throw URLError(.requestBodyStreamExhausted) }
            stream.open()
            defer { stream.close() }
            let grant = try JSONSerialization.jsonObject(with: stream) as? [String: String]
            guard let url = request.url,
                  url.absoluteString == "https://auth.invalid/auth/v1/token?grant_type=id_token",
                  request.httpMethod == "POST", request.value(forHTTPHeaderField: "apikey") == "fixture-publishable",
                  grant == ["provider": "google", "id_token": "fixture-google-id", "access_token": "fixture-google-access",
                            "nonce": "fixture-raw-nonce"],
                  let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            else { throw URLError(.badServerResponse) }
            let session = AuthSession(access_token: "fixture-supabase-access", refresh_token: "fixture-supabase-refresh",
                                      expires_at: 1234567890, user: .init(id: Self.supabaseUser))
            let data = try JSONEncoder().encode(session)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

@MainActor
struct SessionTests {
    @Test func acceptedAccountOccupiesTheSameCalendarCaregiverRoleAndNightsOnBothPhones() throws {
        let sender = UUID().uuidString.lowercased()
        let recipient = UUID().uuidString.lowercased()
        let initial = CalendarMonthParent.setupCaregiver(participant: "co-parent", name: "Co-parent", account: sender, organizer: sender, organizerSage: false)
        let joined = CalendarMonthParent.setupCaregiver(participant: recipient, name: "Sky", account: sender, organizer: sender, organizerSage: false)
        let peerView = CalendarMonthParent.setupCaregiver(participant: recipient, name: "Sky", account: recipient, organizer: sender, organizerSage: false)
        #expect(initial.caregiverID == joined.caregiverID && joined.caregiverID == peerView.caregiverID)
        #expect(initial.isSage == joined.isSage && joined.isSage == peerView.isSage)
        #expect(joined.id == recipient && joined.name == "Sky")
        #expect(!joined.isSelf && peerView.isSelf)
        let local = ScheduleDraft(dateKey: "2026-12-01", zoneID: "America/Chicago", childID: "child")
        let authored = local.cycle(parent: sender, coParent: initial.id)
        let bound = local.cycle(parent: sender, coParent: joined.id)
        let first = try #require(authored.days.date(authored.anchor))
        for offset in 0..<28 {
            let day = authored.days.adding(offset, to: first)
            let actual = bound.holder(on: day)
            #expect(authored.holder(on: day) == (actual == recipient ? joined.caregiverID : actual))
        }
        let legacy = CalendarMonthParent(id: recipient, name: "Mom", isSelf: false, isSage: false)
        #expect(legacy.caregiverID == recipient && legacy.name == "Mom")
        let otherFamily = CalendarMonthParent.setupCaregiver(participant: recipient, name: "Sky", account: recipient, organizer: recipient, organizerSage: true)
        #expect(otherFamily.caregiverID == recipient)
    }

    @Test func setupInvitationRequiresSavedScheduleAndCalendarPresentationForThisMembership() {
        let account = UUID().uuidString
        let family = UUID().uuidString
        let member = UUID().uuidString
        let offer = OrganizerSetupOffer(account: account, family: family, membership: member)
        offer.complete()
        offer.resolve(shown: true)
        #expect(offer.state == nil)
        offer.scheduleSaved()
        offer.skipSchedule()
        offer.complete()
        #expect(!offer.completed)
        offer.scheduleSaved()
        #expect(offer.state == .scheduleSaved)
        offer.complete()
        let restored = OrganizerSetupOffer(account: account, family: family, membership: member)
        #expect(restored.state == .pending)
        #expect(restored.completed)
        #expect(OrganizerSetupOffer(account: UUID().uuidString, family: family, membership: member).state == nil)
        #expect(OrganizerSetupOffer(account: account, family: UUID().uuidString, membership: member).state == nil)
        let rejoined = OrganizerSetupOffer(account: account, family: family, membership: UUID().uuidString)
        #expect(rejoined.state == nil)
        restored.resolve(shown: true)
        offer.scheduleSaved()
        offer.complete()
        offer.resolve(shown: false)
        #expect(offer.state == .shown)
        rejoined.scheduleSaved()
        rejoined.complete()
        rejoined.resolve(shown: false)
        rejoined.resolve(shown: true)
        #expect(rejoined.state == .suppressed)
    }

    @Test(arguments: ["apple", "google"])
    func authenticationKeepsOnlyStructuredParentNameComponents(provider: String) throws {
        let complete = PersonNameInput.providerName(givenName: "María José", familyName: "O’Connor")
        #expect(complete == PersonNameInput(firstName: "María José", lastName: "O’Connor"))
        #expect(PersonNameInput.providerName(givenName: "Kim", familyName: nil) ==
                PersonNameInput(firstName: "Kim", lastName: ""))
        #expect(PersonNameInput.providerName(givenName: nil, familyName: "Ng") ==
                PersonNameInput(firstName: "", lastName: "Ng"))
        #expect(PersonNameInput.providerName(givenName: nil, familyName: nil) == nil)

        var session = AuthSession(access_token: "fixture", refresh_token: "", expires_at: 12345,
                                  user: .init(id: UUID().uuidString, email: "hidden@privaterelay.appleid.com"))
        session.signInProvider = provider
        session.providerName = complete
        let restored = try JSONDecoder().decode(AuthSession.self, from: JSONEncoder().encode(session))
        #expect(restored.user.id == session.user.id)
        #expect(restored.providerName == complete)

        let legacy = Data(#"{"access_token":"fixture","refresh_token":"","expires_at":12345,"user":{"id":"unchanged","email":"hidden@privaterelay.appleid.com","user_metadata":{"full_name":"Only Display Name","name":"Only Display Name"}}}"#.utf8)
        #expect(try JSONDecoder().decode(AuthSession.self, from: legacy).providerName == nil)
    }

    @Test func accountProvidersCanBeEnabledIndependently() throws {
        let decoder = JSONDecoder()
        let apple = try decoder.decode(AccountProviderSettings.self, from: Data(#"{"external":{"apple":true}}"#.utf8))
        #expect(apple.isEnabled(.apple) && !apple.isEnabled(.google))
        let google = try decoder.decode(AccountProviderSettings.self, from: Data(#"{"external":{"google":true}}"#.utf8))
        #expect(google.isEnabled(.google) && !google.isEnabled(.apple))
    }

    @Test func onlyTheCurrentProviderAttemptCanFinish() throws {
        let store = AppStore()
        let first = try #require(store.beginAccountAuthorization())
        #expect(store.beginAccountAuthorization() == nil)
        store.endAccountAuthorization(first)
        let retry = try #require(store.beginAccountAuthorization())
        store.endAccountAuthorization(first)
        #expect(store.beginAccountAuthorization() == nil)
        let stale = AuthSession(access_token: "fixture", refresh_token: "fixture", expires_at: 0, user: .init(id: UUID().uuidString))
        #expect(throws: CancellationError.self) { try store.acceptAccountSession(stale, attempt: first) }
        store.endAccountAuthorization(retry)
        #expect(store.beginAccountAuthorization() != nil)
    }

    @Test func signedOutUpgradeRequiresAuthenticationAndRejectsLateCallbacks() async throws {
        let suite = "TheirWeek.Routing." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("onDevice", forKey: "workspace.choice")
        defaults.set(true, forKey: "setup.started")
        defaults.set(true, forKey: "setup.finished")

        let store = AppStore(workspaceDefaults: defaults)
        #expect(store.showsWelcome)
        #expect(store.familyID == nil && store.records.isEmpty)
        let staleAttempt = try #require(store.beginAccountAuthorization())
        await store.signOut()
        let retry = try #require(store.beginAccountAuthorization())
        let session = AuthSession(access_token: "fixture", refresh_token: "fixture", expires_at: 0,
                                  user: .init(id: UUID().uuidString))
        #expect(throws: CancellationError.self) { try store.acceptAccountSession(session, attempt: staleAttempt) }
        store.endAccountAuthorization(staleAttempt)
        #expect(store.beginAccountAuthorization() == nil)
        #expect(store.accountID == AppStore.localID && store.showsWelcome)
        store.endAccountAuthorization(retry)

        let coldLaunch = AppStore(workspaceDefaults: defaults)
        #expect(coldLaunch.showsWelcome)
        #expect(coldLaunch.familyID == nil && coldLaunch.records.isEmpty)
    }

    @Test func googleRequiresDistinctAppAndServerClientsAndItsOwnCallbackScheme() {
        let appID = "123-ios.apps.googleusercontent.com"
        let serverID = "123-web.apps.googleusercontent.com"
        var info: [String: Any] = [
            "GIDClientID": appID, "GIDServerClientID": serverID,
            "CFBundleURLTypes": [["CFBundleURLSchemes": ["theirweek", "com.googleusercontent.apps.123-ios"]]]
        ]
        #expect(GoogleAccountConfiguration(info: info) != nil)
        info["GIDServerClientID"] = appID
        #expect(GoogleAccountConfiguration(info: info) == nil)
        info["GIDServerClientID"] = serverID
        info["CFBundleURLTypes"] = [["CFBundleURLSchemes": ["theirweek", "com.googleusercontent.apps.123-web"]]]
        #expect(GoogleAccountConfiguration(info: info) == nil)
        info.removeValue(forKey: "GIDClientID")
        #expect(GoogleAccountConfiguration(info: info) == nil)
    }

    @Test func googleSystemCancellationIsQuietAndOtherFailuresAllowRetry() {
        let cancelled = NSError(domain: kGIDSignInErrorDomain, code: GIDSignInError.Code.canceled.rawValue)
        #expect(AccountSignIn.message(for: cancelled) == nil)
        let otherDomain = NSError(domain: "DifferentProvider", code: cancelled.code)
        #expect(AccountSignIn.message(for: otherDomain) == "Sign-in didn’t finish. Try again.")
        let offline = NSError(domain: kGIDSignInErrorDomain, code: GIDSignInError.Code.unknown.rawValue,
                              userInfo: [NSUnderlyingErrorKey: URLError(.notConnectedToInternet)])
        #expect(AccountSignIn.message(for: offline) == "Check your internet connection and try again.")
    }

    @Test func googleIDTokenGrantReturnsTheSupabaseAccount() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GoogleGrantFixture.self]
        let transport = URLSession(configuration: config)
        defer { transport.invalidateAndCancel() }
        let backend = try fixtureBackend(transport: transport)
        let session = try await backend.googleSession(idToken: "fixture-google-id", accessToken: "fixture-google-access",
                                                      nonce: "fixture-raw-nonce")
        #expect(session.user.id == GoogleGrantFixture.supabaseUser)
        #expect(session.access_token == "fixture-supabase-access")
        #expect(session.refresh_token == "fixture-supabase-refresh")
        #expect(session.signInProvider == "google")
    }

    @Test func calendarMirrorKeepsTheOriginalHandoffMappingForSelectedChildren() throws {
        let store = AppStore()
        let civil = FamilyDay(zone: TimeZone(identifier: "America/Chicago")!)
        let names = ["Everett", "Elijah", "Jordon", "Julio"]
        let children = names.map { FamilyRecord(kind: "child", payload: ["name": $0]) }
        let cycle = CustodyCycle(pattern: .weekly, anchor: "2026-11-20", zoneID: civil.calendar.timeZone.identifier,
                                 parentA: "Alexis", parentB: "Patrick", startsWithA: true, alternateChoiceA: true,
                                 blocks: [], handoffMinute: 540, handoffLocation: "Alexis’s home")
        let encoded = String(decoding: try JSONEncoder().encode(cycle), as: UTF8.self)
        let rules = children.map { child in
            var rule = FamilyRecord(kind: "proposal", payload: ["type": "cycle", "child": child.id,
                "status": "approved", "baseRevision": "0", "start": cycle.anchor, "cycle": encoded])
            rule.custodySetupID = "shared-family-agreement"
            return rule
        }
        store.records = children + rules
        let timeline = CustodyTimeline(records: store.records, zone: civil.calendar.timeZone)
        let original = try #require(timeline.handoffs(on: "2026-11-27", childIDs: children.map(\.id)).first)
        let subset = Array(children.prefix(2).map(\.id))
        let edited = HandoffValues(date: original.anchor, minute: 600, location: "School entrance", actorID: "Patrick")
        let terms = try original.proposalFields(proposed: edited, children: subset)
        store.records.append(FamilyRecord(kind: "proposal", payload: terms.merging(["status": "approved", "baseRevision": "4"]) { _, new in new }))
        func exported(_ key: String) throws -> [String: CalendarEventValue] {
            let checked = CustodyTimeline(records: store.records, zone: civil.calendar.timeZone)
            return CalendarMirror.shared.desired(store, day: civil, date: try #require(civil.date(key)), timeline: checked, eventRecords: [])
        }
        let friday = try exported(original.anchor)
        for child in children {
            let value = try #require(friday["custody/" + child.id + "/" + original.anchor])
            #expect(!value.allDay && value.minute == (subset.contains(child.id) ? 600 : 540))
        }
        let child = children[0]
        let errand = FamilyRecord(kind: "proposal", payload: ["type": "pickup", "status": "approved", "baseRevision": "5",
            "start": "2026-11-28", "child": child.id, "replacement": "Patrick", "pickupMinute": "720"])
        store.records.append(errand)
        let independent = try #require(CustodyTimeline(records: store.records, zone: civil.calendar.timeZone)
            .handoffs(anchoredOn: "2026-11-28", child: child.id).filter(\.isIndependent).first)
        let moved = HandoffValues(date: "2026-11-29", minute: 620, location: "Library", actorID: "Morgan")
        let request = try independent.proposalFields(proposed: moved, children: [child.id])
        store.records.append(FamilyRecord(kind: "proposal", payload: request.merging(["status": "approved", "baseRevision": "6"]) { _, new in new }))
        let saturday = try exported(independent.anchor)
        let pickup = try #require(saturday["custody/" + child.id + "/" + independent.anchor])
        #expect(pickup.date == moved.date && pickup.minute == moved.minute && !pickup.allDay)
        #expect(saturday["overnight/" + child.id + "/" + independent.anchor]?.allDay == true)
        let sunday = try exported(moved.date)
        #expect(sunday["custody/" + child.id + "/" + moved.date]?.allDay == true)
    }

    @Test func aLostScheduleWriteRequiresThePersistedProposalTermsAndActingParent() {
        let sent = FamilyRecord(kind: "proposal", payload: ["type": "exception", "proposer": "Patrick", "status": "pending",
                                                            "child": "Everett", "start": "2026-11-27", "replacement": "Alexis"])
        var saved = sent
        saved.revision = 1
        saved.payload["submittedAt"] = "2026-11-25T18:00:00Z"
        saved.payload["recipient"] = "Alexis"
        #expect(saved.confirmsProposalWrite(sent, by: "Patrick"))
        #expect(!saved.confirmsProposalWrite(sent, by: "Alexis"))
        var decision = saved
        decision.payload["status"] = "approved"
        var committed = decision
        committed.revision = 2
        #expect(committed.confirmsProposalWrite(sent, by: "Patrick"))
        var retry = sent
        retry.payload["caregiverNames"] = #"{"Patrick":"Dad","Alexis":"Mom"}"#
        #expect(committed.confirmsProposalWrite(retry, by: "Patrick"))
        #expect(committed.confirmsProposalWrite(decision, by: "Alexis"))
        #expect(!committed.confirmsProposalWrite(decision, by: "Patrick"))
        var withdrawal = saved
        withdrawal.payload["status"] = "withdrawn"
        #expect(!committed.confirmsProposalWrite(withdrawal, by: "Patrick"))
        var revised = sent
        revised.payload["start"] = "2026-11-28"
        #expect(!committed.confirmsProposalWrite(revised, by: "Patrick"))
    }

    @Test func departedRequestParticipantsKeepTheirOwnRecordedNames() {
        let formerParent = UUID().uuidString.lowercased()
        let newParent = UUID().uuidString.lowercased()
        var receipt = FamilyRecord(kind: "proposal", payload: ["status": "approved", "type": "pickup",
            "proposer": formerParent, "caregiverNames": "{\"\(formerParent)\":\"Alexis\"}"])
        let store = AppStore()
        #expect(ScheduleRequestScope.participantName(formerParent, in: receipt, store: store) == "Alexis")
        #expect(ScheduleRequestScope.participantName(newParent, in: receipt, store: store) == nil)
        let current = [CalendarMonthParent(id: newParent, name: "Alexis", isSelf: false, isSage: true)]
        #expect(ScheduleRequestScope.recipientID(for: receipt, parents: current) == nil)
        receipt.payload["recipient"] = "original-recipient"
        #expect(ScheduleRequestScope.recipientID(for: receipt, parents: current) == "original-recipient")
    }

    @Test func pendingRequestUsesTheSameRecipientNameInItsStatusAndByline() throws {
        let store = AppStore()
        let recipient = store.accountID
        let request = FamilyRecord(kind: "proposal", payload: [
            "type": "pickup", "status": "pending", "proposer": "sender", "recipient": recipient,
            "caregiverNames": #"{"sender":"Morgan","\#(recipient)":"Taylor"}"#
        ])
        let name = try #require(ScheduleRequestScope.participantName(recipient, in: request, store: store))
        let people = ScheduleRequestScope.participants(for: request, store: store)
        #expect(ScheduleRequestScope.statusLabel(for: request, parents: people) == "Waiting for " + name)
    }

    @Test(arguments: ["withdrawn", "declined"])
    func closedSwapPreservesNamesAndDeclinesToInferMissingTerms(status: String) throws {
        let store = AppStore()
        let senderID = store.accountID
        var child = FamilyRecord(kind: "child", payload: ["firstName": "New name"])
        child.id = "child-id"
        var receipt = FamilyRecord(kind: "proposal", payload: [
            "type": "swap", "status": status, "child": child.id, "proposer": senderID,
            "replacement": senderID, "returnReplacement": "recipient",
            "start": "2026-11-27", "returnNight": "2026-11-25",
            "caregiverNames": #"{"\#(senderID)":"Patrick","recipient":"Alexis"}"#,
            "childNames": #"{"child-id":"Everett"}"#
        ])
        let names = ScheduleRequestScope.childNames(for: receipt, children: [child])
        #expect(names == ["New name"])
        let parents = ScheduleRequestScope.participants(for: receipt, store: store)
        let day = FamilyDay(zone: try #require(TimeZone(identifier: "America/Chicago")))
        let name = try #require(names.first)
        let plan = try #require(SwapReviewPlan(submitted: receipt, day: day, parents: parents, childNames: [child.id: name]))
        #expect(plan.nights.map { $0.current.caregivers } == ["Patrick", "Alexis"])
        #expect(plan.nights.map { $0.proposed?.name } == ["Alexis", "Patrick"])
        var counter = receipt
        counter.payload["proposer"] = "recipient"
        let counterPlan = try #require(SwapReviewPlan(submitted: counter, day: day, parents: parents, childNames: [:]))
        #expect(counterPlan.nights.filter { $0.side == .cover }.map(\.id) == ["2026-11-27"])
        #expect(counterPlan.nights.map { $0.proposed?.name } == ["Alexis", "Patrick"])

        receipt.author = senderID
        receipt.authorDisplayName = "Pat"
        receipt.payload["caregiverNames"] = nil
        #expect(ScheduleRequestScope.participantName(senderID, in: receipt, store: store) == "Pat")
        #expect(ScheduleRequestScope.participantName("recipient", in: receipt, store: store) == nil)

        receipt.payload["returnReplacement"] = nil
        #expect(ScheduleRequestScope.recipientID(for: receipt, parents: parents) == nil)
        let partial = try #require(SwapReviewPlan(submitted: receipt, day: day, parents: parents, childNames: [:]))
        #expect(partial.nights.map { $0.current.singleParent?.name } == ["Patrick", nil])
        #expect(partial.nights.map { $0.proposed?.name } == [nil, "Patrick"])
        receipt.payload["returnNight"] = nil
        #expect(SwapReviewPlan(submitted: receipt, day: day, parents: parents, childNames: [:]) == nil)
        receipt.author = ""
        receipt.payload["proposer"] = nil
        let authorID = ScheduleRequestScope.senderID(for: receipt)
        #expect(ScheduleRequestScope.participantName(authorID, in: receipt, store: store) == "Pat")
    }

    @Test func scheduleNamePrefersTheProfileAndReadsLegacyMemberships() throws {
        let legacy: [String: String] = [
            "user_id": "other", "member_id": "member", "family_id": "family", "role": "parent",
            "display_name": "Alexis Sherlund", "family_name": "Fixture", "time_zone": "America/Chicago"
        ]
        func member(_ fields: [String: String]) throws -> FamilyMember {
            try JSONDecoder().decode(FamilyMember.self, from: JSONSerialization.data(withJSONObject: fields))
        }
        #expect(try member(legacy).configuredScheduleName == nil)
        #expect(try member(legacy).scheduleName == "Parent")
        var profile = legacy
        profile["display_name"] = "María José O’Connor"
        profile["first_name"] = "María José"
        #expect(try member(profile).scheduleName == "María José")
        profile["display_name"] = "Mom"
        #expect(try member(profile).scheduleName == "María José")
        profile["first_name"] = "Alexandria-Rose"
        #expect(try member(profile).scheduleName == "Alexandria-Rose")
        profile["first_name"] = nil
        #expect(try member(profile).scheduleName == "Mom")
        profile["display_name"] = "Dad"
        #expect(try member(profile).scheduleName == "Dad")
        profile["display_name"] = "Patrick Sherlund"
        for placeholder in ["You", "Me"] {
            profile["first_name"] = placeholder
            #expect(try member(profile).configuredScheduleName == nil)
        }
        profile["display_name"] = "You"
        profile["first_name"] = "You"
        #expect(try member(profile).scheduleName == "Parent")
        #expect(try member(profile).configuredScheduleName == nil)
        profile["first_name"] = "Patrick"
        #expect(try member(profile).configuredScheduleName == "Patrick")
    }

    @Test func namesakeAdultPickerLabelsFollowMembershipIdentityInEitherParentsOrder() {
        func member(_ id: String, membership: String, surname: String, role: String) -> FamilyMember {
            FamilyMember(id: id, memberID: membership, familyID: "home", name: "Mary Ann " + surname,
                         role: role, familyName: "Calendar", zone: "America/Chicago", firstName: "Mary Ann")
        }
        let first = member("first-account", membership: "01", surname: "Ng", role: "parent")
        let second = member("second-account", membership: "02", surname: "Brown", role: "parent")
        let viewer = member("viewer-account", membership: "03", surname: "Bell", role: "viewer")
        for roster in [[first, second, viewer], [second, first, viewer]] {
            let picker = Dictionary(uniqueKeysWithValues: roster.map { ($0.pickerName(in: roster), $0.id) })
            #expect(picker["Mary Ann (Parent 1)"] == first.id)
            #expect(picker["Mary Ann (Parent 2)"] == second.id)
            #expect(picker["Mary Ann (Viewer)"] == viewer.id)
            #expect(roster.allSatisfy { $0.displayName == "Mary Ann" })
        }
    }

    @Test func offlineAccessExpiresAndRejectsClockReversal() {
        let checked = Date(timeIntervalSince1970:500_000)
        #expect(AppStore.canReadCachedParent(checked:checked,now:checked.addingTimeInterval(86399)))
        #expect(!AppStore.canReadCachedParent(checked:checked,now:checked.addingTimeInterval(86400)))
        #expect(!AppStore.canReadCachedParent(checked:checked,now:checked.addingTimeInterval(-1)))
    }
    @Test func notificationRouteRequiresTwoOpaqueIdentifiers() {
        let family = UUID(), proposal = UUID()
        #expect(CalendarAlert(payload:["family":family.uuidString,"proposal":proposal.uuidString])?.proposal == proposal.uuidString.lowercased())
        #expect(CalendarAlert(payload:["family":"invalid","proposal":proposal.uuidString]) == nil)
        #expect(CalendarAlert(payload:[:]) == nil)
    }
    @Test func postgresFractionalTimestampDecodes() throws {
        let data = Data(#"{"id":"1","family_id":"2","kind":"meal","author":"3","payload":{"food":"Rice"},"revision":1,"recipients":[],"created_at":"2026-11-23T13:01:03.162341+00:00"}"#.utf8)
        let record = try JSONDecoder.familyDecoder().decode(FamilyRecord.self,from:data)
        #expect(record.payload["food"] == "Rice")
    }
}

#if THEIRWEEK_POSTGREST_INTEGRATION && DEBUG && targetEnvironment(simulator)
/// Suspends each RPC until the routing test supplies its response or cancels its task.
private final class SuspendedFamilyRequest: URLProtocol {
    static let arrivals = AsyncStream.makeStream(of: SuspendedFamilyRequest.self)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Self.arrivals.continuation.yield(self) }
    override func stopLoading() {}

    func respond(to rpc: String, status: Int = 200) throws {
        let url = try #require(request.url)
        try #require(url.path == "/rest/v1/rpc/" + rpc)
        let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("[]".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
struct NativeBackendIntegrationTests {
    @Test func retryingAnEarlierParentsProfileSaveCannotWriteIntoTheCurrentAccount() async throws {
        let previous = UUID().uuidString
        let current = UUID().uuidString
        let session = AuthSession(access_token: "fixture", refresh_token: "", expires_at: .greatestFiniteMagnitude,
                                  user: .init(id: current), signInProvider: "apple")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GoogleGrantFixture.self]
        let transport = URLSession(configuration: config)
        defer { transport.invalidateAndCancel() }
        let client = try fixtureBackend(transport: transport, session: session)
        let store = AppStore(fixtureClient: client, userID: current)
        await #expect(throws: CancellationError.self) {
            try await store.saveParentProfile(PersonNameInput(firstName: "Old", lastName: "Account"), for: previous)
        }
        #expect(store.accountID == current)
        #expect(store.parentProfile == .loading)
    }

    fileprivate struct Fixture: Decodable {
        struct Account: Decodable {
            let id: String
            let jwt: String
        }
        let gatewayURL: URL
        let familyID: String
        let childID: String
        let parent: Account
        let coparent: Account
        let outsider: Account

        @MainActor func store(_ account: Account) throws -> AppStore {
            let client = try BackendClient(fixtureURL: gatewayURL, authenticatedUser: account.id, accessToken: account.jwt)
            return AppStore(fixtureClient: client, userID: account.id)
        }
    }

    @Test(.timeLimit(.minutes(1))) func cancelledFamilyLookupKeepsOpeningUntilTheReplacementFinishes() async throws {
        let user = UUID().uuidString
        let session = AuthSession(access_token: "fixture-access", refresh_token: "fixture-refresh",
                                  expires_at: Date().addingTimeInterval(600).timeIntervalSince1970,
                                  user: .init(id: user), signInProvider: "google")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SuspendedFamilyRequest.self]
        let transport = URLSession(configuration: config)
        defer { transport.invalidateAndCancel() }
        let backend = try fixtureBackend(transport: transport, session: session)
        let store = AppStore(fixtureClient: backend, userID: user)
        var requests = SuspendedFamilyRequest.arrivals.stream.makeAsyncIterator()

        let original = Task { await store.refresh() }
        let firstRequest = try #require(await requests.next())
        #expect(firstRequest.request.url?.lastPathComponent == "get_memberships")
        original.cancel()
        await original.value
        #expect(store.signedIn && store.familyResolution == .waiting)

        let earlier = Task { await store.refresh() }
        let earlierRequest = try #require(await requests.next())
        let current = Task { await store.refresh() }
        let currentRequest = try #require(await requests.next())
        try earlierRequest.respond(to: "get_memberships", status: 503)
        await earlier.value
        #expect(store.familyResolution == .waiting)

        try currentRequest.respond(to: "get_memberships", status: 503)
        await current.value
        #expect(store.familyResolution == .unavailable)

        let retry = Task { await store.refresh() }
        let membership = try #require(await requests.next())
        #expect(store.familyResolution == .waiting)
        try membership.respond(to: "get_memberships")
        let pendingInvites = try #require(await requests.next())
        #expect(store.signedIn && store.familyResolution == .waiting)
        try pendingInvites.respond(to: "list_my_requests")
        await retry.value
        #expect(store.familyResolution == .ready && store.online)
        #expect(store.accountID == user && store.familyID == nil && store.pendingRequests.isEmpty)
    }

    @Test func freshGoogleVerificationRejectsAnotherParentAndAnExpiredAttempt() async throws {
        let originalUser = UUID().uuidString
        let client = try BackendClient(fixtureURL: #require(URL(string: "http://127.0.0.1:1")),
                                       authenticatedUser: originalUser, accessToken: "fixture-original")
        let store = AppStore(fixtureClient: client, userID: originalUser)
        let attempt = try #require(store.beginAccountAuthorization())
        let other = AuthSession(access_token: "fixture-other", refresh_token: "fixture-refresh", expires_at: 1234567890,
                                user: .init(id: UUID().uuidString), signInProvider: "google")
        await #expect(throws: WeekError.self) { try await store.deleteAfterReauthentication(other, attempt: attempt) }
        store.endAccountAuthorization(attempt)
        let retry = try #require(store.beginAccountAuthorization())
        let same = AuthSession(access_token: "fixture-same", refresh_token: "fixture-refresh", expires_at: 1234567890,
                               user: .init(id: originalUser), signInProvider: "google")
        await #expect(throws: CancellationError.self) { try await store.deleteAfterReauthentication(same, attempt: attempt) }
        #expect(store.accountID == originalUser && store.signedIn)
        store.endAccountAuthorization(retry)
    }

    @Test func twoParentsShareEventsAndApproveChangesWhileOutsiderIsDenied() async throws {
        let caches = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
        let file = caches.appendingPathComponent("TheirWeekPostgRESTFixture.json")
        let credentials = try Data(contentsOf: file)
        try FileManager.default.removeItem(at: file)
        let fixture = try JSONDecoder().decode(Fixture.self, from: credentials)
        let parent = try fixture.store(fixture.parent)
        let coparent = try fixture.store(fixture.coparent)
        let outsider = try fixture.store(fixture.outsider)

        for member in [parent, coparent] {
            await member.refresh()
            try #require(member.online)
            try #require(member.role == "parent")
            try #require(member.familyID == fixture.familyID)
            #expect(Set(member.members.map(\.id)) == Set([fixture.parent.id, fixture.coparent.id]))
            #expect(member.children.contains { $0.id == fixture.childID })
        }
        await outsider.refresh()
        try #require(outsider.online)
        #expect(outsider.role == "pending")
        #expect(outsider.familyID == nil)
        #expect(outsider.memberships.isEmpty && outsider.records.isEmpty)
        do {
            _ = try await outsider.rpc("sync_family_window", ["p_family_id": fixture.familyID, "p_known_version": ""])
            Issue.record("The unrelated account could read the family's snapshot.")
        } catch let error as BackendError { #expect(error.status == 403) }

        let event = FamilyRecord(kind: "event", payload: ["date": "2027-01-04", "title": "Library visit",
                                                          "child": fixture.childID, "category": "other", "allDay": "true"])
        try await parent.save(event)
        try await parent.save(event)
        await coparent.refresh()
        var edited = try #require(coparent.records.first { $0.id == event.id })
        #expect(edited.revision == 1 && edited.author == parent.accountID)
        edited.payload["title"] = "Library story hour"
        try await coparent.save(edited)
        await parent.refresh()
        let received = try #require(parent.records.first { $0.id == event.id })
        #expect(received.payload["title"] == "Library story hour" && received.revision == 2)
        do {
            _ = try await outsider.rpc("delete_record", ["p_family_id": fixture.familyID, "p_id": received.id,
                                                         "p_expected_revision": received.revision, "p_operation_id": UUID().uuidString])
            Issue.record("The unrelated account could delete a family event.")
        } catch let error as BackendError { #expect(error.status == 403) }
        try await parent.remove(received)
        await coparent.refresh()
        #expect(!coparent.records.contains { $0.id == event.id })

        let before = parent.approvedRevision
        let proposal = FamilyRecord(kind: "proposal", payload: [
            "type": "exception", "child": fixture.childID, "status": "pending", "proposer": parent.accountID,
            "baseRevision": String(before), "start": "2027-03-14", "end": "2027-03-14", "replacement": coparent.accountID
        ])
        try await parent.save(proposal)
        await coparent.refresh()
        var decision = try #require(coparent.records.first { $0.id == proposal.id })
        #expect(decision.payload["status"] == "pending" && decision.revision == 1)
        decision.payload["status"] = "approved"
        do {
            try await parent.save(decision)
            Issue.record("The proposing parent could approve their own change.")
        } catch let error as BackendError { #expect(error.status == 403) }
        try await coparent.save(decision)
        try await coparent.save(decision)
        await parent.refresh()
        let approved = try #require(parent.records.first { $0.id == proposal.id })
        #expect(approved.payload["status"] == "approved" && approved.revision == 2)
        #expect(parent.approvedRevision == before + 1)

        var device = ScheduleDraft(pattern: .weekly, dateKey: "2028-04-03", zoneID: parent.familyZone.identifier)
        device.childID = fixture.childID
        let prepared = try parent.preparingToShare(device, for: fixture.childID)
        let scope = parent.calendarDraftScope
        defer { CalendarDraftVault.eraseSession(for: scope) }
        try CalendarDraftVault.apply(prepared, for: scope)
        let restored = try #require(parent.savedCustodySchedule(for: fixture.childID))
        let intent = try #require(restored.shareAttempt?.record)
        let repeated = try parent.preparingToShare(restored, for: fixture.childID)
        #expect(repeated.shareAttempt?.record == intent)
        let target = try #require(FamilyDay(zone: parent.familyZone).date(device.dateKey))
        #expect(FamilyCalendarData.custody(on: target, child: fixture.childID, records: coparent.records, zone: coparent.familyZone).holder == nil)

        await DeviceCustodySharing.shared.send(restored, store: parent)
        // An interrupted acknowledgement can cause the saved immutable request to be replayed.
        try await parent.save(intent)
        await coparent.refresh()
        let requests = coparent.records.filter { $0.id == intent.id }
        #expect(requests.count == 1)
        var acceptance = try #require(requests.first)
        #expect(acceptance.payload["status"] == "pending" && acceptance.revision == 1)
        #expect(!coparent.hasApprovedCustody(for: fixture.childID))
        acceptance.payload["status"] = "approved"
        do {
            try await parent.save(acceptance)
            Issue.record("The requesting parent approved their own on-device schedule.")
        } catch let error as BackendError { #expect(error.status == 403) }
        try await coparent.save(acceptance)
        await parent.refresh()
        for member in [parent, coparent] {
            #expect(member.hasApprovedCustody(for: fixture.childID))
            #expect(FamilyCalendarData.custody(on: target, child: fixture.childID, records: member.records,
                                              zone: member.familyZone).holder == parent.accountID)
        }

        let sibling = FamilyRecord(kind: "child", payload: ["name": "Second child"])
        try await parent.save(sibling)
        var first = ScheduleDraft(dateKey: "2029-04-02", zoneID: parent.familyZone.identifier)
        first.childID = fixture.childID
        var second = first
        second.childID = sibling.id
        second.pattern = .weekly
        second.startsWithA = false
        second.timed = true
        second.handoffMinute = 8 * 60
        let plans = try await parent.saveCustodySetup([first, second])
        #expect(plans.count == 2)
        let submitted = try plans.map { try #require($0.shareAttempt?.record.id) }
        let replay = try await parent.saveCustodySetup([second, first])
        #expect(Set(replay.compactMap { $0.shareAttempt?.record.id }) == Set(submitted))
        second.initialPickupMinute = 540
        let amended = try await parent.saveCustodySetup([first, second])
        #expect(Set(amended.compactMap { $0.shareAttempt?.record.id }) == Set(submitted))
        let siblingRequestID = try #require(amended.first { $0.childID == sibling.id }?.shareAttempt?.record.id)
        let correction = try #require(parent.records.first { $0.id == siblingRequestID })
        #expect(correction.revision == 2)
        _ = try await parent.saveCustodySetup([second, first])
        #expect(parent.records.first { $0.id == siblingRequestID }?.revision == correction.revision)
        await coparent.refresh()
        let start = try #require(second.cycle(parent: parent.accountID, coParent: coparent.accountID).days.date(second.dateKey))
        #expect(FamilyCalendarData.custody(on: start, child: sibling.id, records: coparent.records,
                                          zone: coparent.familyZone).holder == nil)
        for id in submitted {
            var pending = try #require(coparent.records.first { $0.id == id })
            #expect(pending.payload["status"] == "pending")
            pending.payload["status"] = "approved"
            try await coparent.save(pending)
        }
        await parent.refresh()
        for member in [parent, coparent] {
            let familyDay = FamilyDay(zone: member.familyZone)
            let firstPickup = try #require(CalendarMirror.shared.custodyEvent(member, day: familyDay, date: start, child: sibling))
            #expect(!firstPickup.allDay && firstPickup.minute == 540 && firstPickup.title.hasPrefix("Pickup · "))
            let transfer = try #require(CalendarMirror.shared.custodyEvent(member, day: familyDay, date: familyDay.adding(7, to: start), child: sibling))
            #expect(!transfer.allDay && transfer.minute == 480 && transfer.title.hasPrefix("Handoff · "))
            for plan in amended {
                let expected = plan.cycle(parent: parent.accountID, coParent: coparent.accountID)
                for offset in 0..<expected.cycleLength {
                    let date = expected.days.adding(offset, to: start)
                    let actual = FamilyCalendarData.custody(on: date, child: plan.childID, records: member.records, zone: member.familyZone)
                    #expect((actual.incoming ?? actual.holder) == expected.holder(on: date))
                    #expect(actual.handoff == expected.handoff(on: date))
                    #expect(actual.initialPickup == expected.custody(on: date).initialPickup)
                }
            }
        }

        // One sibling's incoming change can remain pending while the parent edits the other sibling.
        let firstAgreement = first.cycle(parent: parent.accountID, coParent: coparent.accountID)
        var incoming = ScheduleDraft(cycle: firstAgreement, parentID: coparent.accountID, childID: first.childID)
        incoming.startsWithA.toggle()
        let suggestion = try coparent.custodyProposal(incoming, for: first.childID)
        try await coparent.save(suggestion)
        await parent.refresh()
        let originalRequest = try #require(parent.records.first { $0.id == suggestion.id })
        #expect(originalRequest.payload["status"] == "pending")
        #expect(originalRequest.payload["proposer"] == coparent.accountID)

        second.initialPickupMinute = 615
        let mixed = try await parent.saveCustodySetup([first, second])
        #expect(mixed.first { $0.childID == first.childID }?.shareAttempt == nil)
        let siblingCorrectionID = try #require(mixed.first { $0.childID == second.childID }?.shareAttempt?.record.id)
        await coparent.refresh()
        for member in [parent, coparent] {
            #expect(member.records.first { $0.id == originalRequest.id } == originalRequest)
            let pending = member.records.filter { $0.kind == "proposal" && $0.payload["status"] == "pending" }
            #expect(Set(pending.map(\.id)) == Set([suggestion.id, siblingCorrectionID]))
            let updated = try #require(pending.first { $0.id == siblingCorrectionID })
            #expect(CustodyCycle.decode(updated.payload)?.initialPickupMinute == 615)
            let agreed = FamilyCalendarData.custody(on: start, child: first.childID, records: member.records, zone: member.familyZone)
            #expect((agreed.incoming ?? agreed.holder) == firstAgreement.holder(on: start))
        }

        // Calendar can revise the selected siblings while setup for a newly added child is unfinished.
        let third = FamilyRecord(kind: "child", payload: ["name": "Third child"])
        try await parent.save(third)
        let unfinished = CustodySetupDraft(scope: scope, children: parent.children.map(CustodySetupChild.init), sharedSchedule: first)
        try CalendarDraftVault.saveCustodySetup(unfinished, for: scope)
        second.initialPickupLocation = "Library"
        let subset = Set([first.childID, second.childID])
        let selectedPlans = try await parent.saveCustodySetup([first, second], editingChildIDs: subset)
        #expect(Set(selectedPlans.map(\.childID)) == subset)
        #expect(try CalendarDraftVault.custodySetup(for: scope) == unfinished)
        await coparent.refresh()
        for member in [parent, coparent] {
            #expect(member.records.first { $0.id == originalRequest.id } == originalRequest)
            let changed = try #require(member.records.first { $0.id == siblingCorrectionID })
            #expect(CustodyCycle.decode(changed.payload)?.initialPickupLocation == "Library")
            #expect(!member.records.contains { $0.kind == "proposal" && $0.payload["child"] == third.id })
        }

        let nights = SwapNights(taking: ["2029-04-04", "2029-04-18", "2029-05-02"],
                                giving: ["2029-04-11", "2029-04-25"])
        let ids = [first.childID, second.childID]
        let revision = parent.approvedRevision
        var swap = FamilyRecord(kind: "proposal", payload: try nights.fields(takerID: parent.accountID, otherID: coparent.accountID))
        swap.payload.merge(["type": "swap", "status": "pending", "proposer": parent.accountID,
                            "child": ids[0], "childIDs": String(decoding: try JSONEncoder().encode(ids), as: UTF8.self),
                            "baseRevision": String(revision)]) { _, new in new }
        try await parent.save(swap)
        try await parent.save(swap)
        await coparent.refresh()
        let proposed = coparent.records.filter { $0.id == swap.id }
        #expect(proposed.count == 1)
        let swapReceipt = try #require(parent.records.first { $0.id == swap.id })
        #expect(swapReceipt == proposed.first)
        #expect(swapReceipt.payload["recipient"] == coparent.accountID)
        #expect(swapReceipt.payload["submittedAt"]?.hasSuffix("Z") == true)

        // Another client can compose before it receives the mailbox update.
        // The server rejects the occupied date; the same draft ID can be sent
        // on a free date and the agreed overnight stays unchanged.
        let otherChild = FamilyRecord(kind: "child", payload: ["name": "Wire sibling"])
        try await coparent.save(otherChild)
        var handoff = FamilyRecord(kind: "proposal", payload: [
            "type": "pickup", "child": otherChild.id, "start": "2029-04-04", "pickupMinute": "515",
            "replacement": coparent.accountID, "status": "pending", "proposer": coparent.accountID,
            "baseRevision": String(revision)])
        do {
            try await coparent.save(handoff)
            Issue.record("An occupied swap date was reserved by a different sibling.")
        } catch let error as BackendError {
            #expect(error.status == 409 && error.message.contains("2029-04-04"))
        }
        handoff.payload["start"] = "2029-04-05"
        try await coparent.save(handoff)
        await parent.refresh()
        var pickup = try #require(parent.records.first { $0.id == handoff.id })
        #expect(pickup.payload["recipient"] == parent.accountID && pickup.payload["pickupMinute"] == "515")
        #expect(parent.records.first { $0.id == swap.id } == swapReceipt)
        pickup.payload["status"] = "declined"
        try await parent.save(pickup)
        await coparent.refresh()
        #expect(coparent.records.first { $0.id == handoff.id }?.payload["status"] == "declined")

        var acceptedSwap = try #require(proposed.first)
        #expect(acceptedSwap.revision == 1 && ScheduleRequestScope.childIDs(in: acceptedSwap) == ids)
        #expect(SwapNights(payload: acceptedSwap.payload, takingParent: coparent.accountID) ==
            SwapNights(taking: nights.giving, giving: nights.taking))
        let familyDay = FamilyDay(zone: parent.familyZone)
        func verify(_ member: AppStore, accepted: Bool) throws {
            let timeline = CustodyTimeline(records: member.records, zone: member.familyZone)
            for child in ids {
                for key in nights.taking.union(nights.giving) {
                    let date = try #require(familyDay.date(key))
                    let withSender = nights.taking.contains(key) == accepted
                    #expect(timeline.custody(on: date, child: child).overnightOwner == (withSender ? parent.accountID : coparent.accountID))
                }
            }
        }
        try verify(coparent, accepted: false)
        acceptedSwap.payload["status"] = "approved"
        try await coparent.save(acceptedSwap)
        try await coparent.save(acceptedSwap)
        await parent.refresh()
        for member in [parent, coparent] {
            #expect(member.approvedRevision == revision + 1)
            try verify(member, accepted: true)
        }

        // Accept a pickup by the other caregiver on a released swap night.
        // It changes the agreed time and location while preserving that night's owner.
        let pickupDay = "2029-04-04"
        let changedPickup = FamilyRecord(kind: "proposal", payload: [
            "type": "pickup", "child": ids[0], "childIDs": String(decoding: try JSONEncoder().encode(ids), as: UTF8.self),
            "start": pickupDay, "pickupMinute": "555", "location": "Library",
            "replacement": coparent.accountID, "proposer": parent.accountID, "status": "pending",
            "baseRevision": String(parent.approvedRevision)])
        try await parent.save(changedPickup)
        await coparent.refresh()
        var pickupDecision = try #require(coparent.records.first { $0.id == changedPickup.id })
        pickupDecision.payload["status"] = "approved"
        try await coparent.save(pickupDecision)
        await parent.refresh()
        let pickupDate = try #require(familyDay.date(pickupDay))
        let expectedPickup = CustodyPickup(time: familyDay.time(on: pickupDate, minute: 555), parentID: coparent.accountID, location: "Library")
        for member in [parent, coparent] {
            let timeline = CustodyTimeline(records: member.records, zone: member.familyZone)
            for child in ids {
                let day = timeline.custody(on: pickupDate, child: child)
                #expect(day.overnightOwner == parent.accountID)
                #expect(day.pickup == expectedPickup)
            }
        }
    }
}
#endif

struct FamilyAccountNameTests {
    @Test func trimsNameComponentsAndRequiresFirstName() {
        let complete = PersonNameInput(firstName: "  Mary Ann\n", lastName: "\tO’Connor ")
        #expect(complete.displayName == "Mary Ann O’Connor")
        #expect(complete.isValid)
        let firstOnly = PersonNameInput(firstName: " Amara ", lastName: " \n")
        #expect(firstOnly.displayName == "Amara")
        #expect(firstOnly.isValid)
        #expect(!PersonNameInput(firstName: " \t", lastName: "O’Connor").isValid)
    }

    @Test func checksCombinedNameAgainstPostgresUnicodeScalarLimit() {
        let first = String(repeating: "e\u{301}", count: 49)
        let fitting = PersonNameInput(firstName: first, lastName: "A")
        #expect(fitting.displayName.unicodeScalars.count == 100)
        #expect(fitting.isValid)
        let oversized = PersonNameInput(firstName: first, lastName: "A\u{301}")
        #expect(oversized.displayName.unicodeScalars.count == 101)
        #expect(!oversized.isValid)
    }
}

@MainActor
struct AppearancePaletteTests {
    @Test func reducedMotionShowsAnAwakeOrSleepingOwlWithTheChosenScarf() throws {
        let animation = try #require(LottieAnimation.named("WoodlandOwl"))
        let view = LottieAnimationView(animation: animation, configuration: LottieConfiguration(renderingEngine: .mainThread))
        let playback = WoodlandOwl.Playback()
        let dusk = try #require(view.frameTime(forMarker: "Dusk"))
        let night = try #require(view.frameTime(forMarker: "Night"))
        #expect(night > dusk)
        let scarf = AnimationKeypath(keypath: "Scarf.Silk.Dye.Color")
        #expect(view.allHierarchyKeypaths().contains("Scarf.Silk.Dye.Color"))
        for (dark, hue) in [(false, Hue.blue), (true, .fern), (false, .blue)] {
            playback.update(view, night: dark, hue: hue, animate: false)
            #expect(view.currentFrame == (dark ? night : dusk))
            #expect(!view.isAnimationPlaying)
            let openEyes = view.getValue(for: AnimationKeypath(keypath: "Bright eyes.Transform.Opacity"), atFrame: view.currentFrame) as? LottieVector1D
            #expect(openEyes?.value == (dark ? 100 : 0))
            #expect(view.getValue(for: scarf, atFrame: view.currentFrame) as? LottieColor == UIColor(hue.color(dark: dark)).lottieColorValue)
        }
    }

    @Test func moonRisesAndMovesAcrossTheSkyDuringDusk() throws {
        let animation = try #require(LottieAnimation.named("WoodlandOwl"))
        let view = LottieAnimationView(animation: animation, configuration: LottieConfiguration(renderingEngine: .mainThread))
        let dusk = try #require(view.frameTime(forMarker: "Dusk"))
        let night = try #require(view.frameTime(forMarker: "Night"))
        let position = AnimationKeypath(keypath: "Rising moon.Transform.Position")
        let start = try #require(view.getValue(for: position, atFrame: dusk) as? LottieVector3D)
        let finish = try #require(view.getValue(for: position, atFrame: night) as? LottieVector3D)
        #expect(finish.y < start.y)
        #expect(finish.x > start.x)
    }

    private func luminance(_ color: Color) throws -> Double {
        func linear(_ component: CGFloat) -> Double {
            let value = Double(component)
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        try #require(UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a))
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    @Test func everyAccentKeepsTheDateNumeralReadable() throws {
        for dark in [false, true] {
            for hue in Hue.allCases {
                let luma = try luminance(hue.color(dark: dark))
                let ratio = dark ? (luma + 0.05) / 0.05 : 1.05 / (luma + 0.05)
                #expect(ratio >= 4.5, "\(hue.label) date numeral in \(dark ? "dark" : "light") appearance")
            }
        }
    }

    @Test func primaryActionMatchesTheActiveAccentAndKeepsContrastInEveryState() throws {
        let user = UUID().uuidString
        let appearance = Appearance(user: user)
        defer {
            for key in ["mode", "light", "dark"] {
                UserDefaults.standard.removeObject(forKey: "appearance." + user + "." + key)
            }
        }
        for scheme in [ColorScheme.light, .dark] {
            let night = scheme == .dark
            appearance.mode = night ? "Dark" : "Light"
            let opposite: ColorScheme = night ? .light : .dark
            for hue in Hue.allCases {
                if night { appearance.dark = hue } else { appearance.light = hue }
                let resting = appearance.primaryActionColors(for: opposite, enabled: true, pressed: false)
                let pressing = appearance.primaryActionColors(for: opposite, enabled: true, pressed: true)
                let disabled = appearance.primaryActionColors(for: opposite, enabled: false, pressed: false)
                #expect(resting.fill == hue.color(dark: night))
                #expect(pressing.fill != resting.fill)
                #expect(disabled.fill != resting.fill)
                #expect(disabled.fill == appearance.primaryActionColors(for: opposite, enabled: false, pressed: true).fill)
                for colors in [resting, pressing, disabled] {
                    let surface = try luminance(colors.fill)
                    let label = try luminance(colors.label)
                    #expect((max(surface, label) + 0.05) / (min(surface, label) + 0.05) >= 4.5,
                            "\(hue.label) primary action in \(scheme) appearance")
                }
            }
        }
        appearance.mode = "System"
        appearance.light = .berry
        appearance.dark = .fern
        #expect(appearance.primaryActionColors(for: .light, enabled: true, pressed: false).fill == Hue.berry.color(dark: false))
        #expect(appearance.primaryActionColors(for: .dark, enabled: true, pressed: false).fill == Hue.fern.color(dark: true))
        for scheme in [ColorScheme.light, .dark] {
            let resting = appearance.primaryActionColors(for: scheme, enabled: true, pressed: false, role: .destructive)
            let pressed = appearance.primaryActionColors(for: scheme, enabled: true, pressed: true, role: .destructive)
            let disabled = appearance.primaryActionColors(for: scheme, enabled: false, pressed: false, role: .destructive)
            #expect(resting.fill != appearance.tint(for: scheme))
            #expect(pressed.fill != resting.fill)
            #expect(disabled.fill == appearance.primaryActionColors(for: scheme, enabled: false, pressed: false).fill)
            for colors in [resting, pressed, disabled] {
                let fill = try luminance(colors.fill)
                let label = try luminance(colors.label)
                #expect((max(fill, label) + 0.05) / (min(fill, label) + 0.05) >= 4.5,
                        "Destructive primary action in \(scheme) appearance")
            }
        }
    }
}

struct CoParentInvitationTests {
    private var contact: CoParentContact {
        CoParentContact(firstName: "Érin & Jo", lastName: "López-Smith", channel: .email, destination: "erin+family@example.org")
    }
    @Test func validatesTheEmailFormInReadingOrder() {
        var draft = CoParentContact()
        #expect(draft.firstInvalidField == .first)
        draft.firstName = " Alexis "
        #expect(draft.firstInvalidField == .last)
        draft.lastName = " Sherlund "
        #expect(draft.firstInvalidField == .destination)
        draft.destination = "alexis@example."
        #expect(draft.issue(for: .destination) == "Complete the email address after @.")
        draft.destination = "  alexis+setup@example.org "
        #expect(draft.valid)
        #expect(draft.normalized == CoParentContact(firstName: "Alexis", lastName: "Sherlund",
                                                    destination: "alexis+setup@example.org"))
    }

    @Test(arguments: ["erin@", "erin@example.org,other@example.org", "erin@example.org\nBcc: other@example.org",
                      "erin@.example.org", ".erin@example.org", "erin@-example.org", "erin@exa mple.org"])
    func rejectsInvalidSingleRecipientAddresses(_ email: String) {
        var updated = contact
        updated.destination = email
        #expect(updated.firstInvalidField == .destination)
    }

    @Test func loadsLegacyPhoneContactAndKeepsTheIssuedLinkWhenAddingAnEmail() throws {
        let id = UUID(), requestID = UUID()
        let bytes = try JSONSerialization.data(withJSONObject: [
            "contact": ["firstName": contact.firstName, "lastName": contact.lastName, "channel": "text", "destination": "+13125550100"],
            "requestID": requestID.uuidString, "submitted": true,
            "receipt": ["id": id.uuidString, "code": "ABCD2345EFGH", "expires_at": Date.now.addingTimeInterval(86400).timeIntervalSinceReferenceDate]
        ])
        let loaded = try JSONDecoder().decode(CoParentInviteDraft.self, from: bytes)
        #expect(loaded.emailReceipt == nil)
        var editing = loaded.contact.emailOnly
        #expect(editing.firstName == contact.firstName && editing.lastName == contact.lastName)
        #expect(editing.destination.isEmpty && editing.firstInvalidField == .destination)
        editing.destination = contact.destination
        #expect(editing.valid)
        #expect(loaded.contact.destination == "+13125550100")
        #expect(loaded.receipt?.id == id && loaded.receipt?.code == "ABCD2345EFGH")
        let addressed = loaded.preparing(editing)
        #expect(addressed.contact == contact)
        #expect(addressed.receipt == loaded.receipt)
        #expect(addressed.requestID == requestID)
    }

    @MainActor @Test func explicitSignInHandoffSurvivesRelaunchWithoutReplacingTheFamilysSentInvitation() throws {
        let storage = try SnapshotStore()
        let account = UUID().uuidString
        let unassigned = CoParentInviteScope(account: account, family: nil)
        let selected = CoParentInviteScope(account: account, family: UUID().uuidString)
        let initial = CoParentInviteBook(storage: storage)
        defer { try? initial.clear(account: account) }
        var earlier = CoParentInviteDraft(contact: contact)
        earlier.emailReceipt = CoParentEmailReceipt(id: UUID(), requestID: earlier.requestID, firstName: contact.firstName,
                                                   lastName: contact.lastName, email: contact.destination,
                                                   expiresAt: .now.addingTimeInterval(86400), status: .sent)
        try initial.save(earlier, scope: selected)
        var typed = contact
        typed.destination = "revised+family@example.org"
        try initial.stageForSignIn(typed, from: unassigned)
        let reopened = CoParentInviteBook(storage: storage)
        #expect(reopened.hasSignInHandoff(for: selected))
        #expect(try reopened.completeSignIn(in: selected) == typed)
        let filled = try #require(reopened.current(selected))
        #expect(filled.editingContact == typed && filled.emailReceipt == earlier.emailReceipt)
        #expect(filled.requestID == earlier.requestID && !reopened.hasSignInHandoff(for: selected))
        #expect(try reopened.completeSignIn(in: selected) == nil)
        try reopened.stageForSignIn(typed, from: unassigned)
        try reopened.cancelSignInHandoff(in: unassigned)
        #expect(!reopened.hasSignInHandoff(for: unassigned))
        #expect(reopened.current(unassigned)?.editingContact == typed)
    }

    @Test func retryPreservesAttemptThroughAnUncertainDeliveryUntilTheInvitationIsKnownToBeExpired() {
        let now = Date()
        let draft = CoParentInviteDraft(contact: contact)
        #expect(draft.preparing(contact, now: now.addingTimeInterval(172800)).requestID == draft.requestID)
        var attempted = draft
        attempted.attemptedAt = now
        #expect(attempted.preparing(contact, now: now).requestID == draft.requestID)
        #expect(attempted.preparing(contact, now: now.addingTimeInterval(86401)).requestID == draft.requestID)
        var live = attempted
        let expiry = now.addingTimeInterval(100)
        live.receipt = ParentInviteReceipt(id: UUID(), code: "ABCD2345EFGH", expiresAt: expiry)
        #expect(live.preparing(contact, now: now).requestID == draft.requestID)
        #expect(live.preparing(contact, now: expiry).requestID != draft.requestID)
        var changed = contact; changed.destination = "another@example.org"
        #expect(live.preparing(changed, now: now).receipt == nil)
        #expect(live.preparing(changed, now: now).requestID != draft.requestID)
    }

}

@MainActor
struct ChildSetupDraftTests {
    private final class Storage: ChildSetupStorage {
        var familyID: String? = "family-a"
        var calendarDraftScope: String { "parent|" + (familyID ?? "local") }
        let role = "parent"
        var children: [FamilyRecord] = []
        var writes: [FamilyRecord] = []
        var afterWrite: ((FamilyRecord) async throws -> Void)?
        private var receipts: [FamilyRecord] = []
        private var server: [FamilyRecord] = []

        func save(_ record: FamilyRecord) async throws {
            writes.append(record)
            let repeated = receipts.contains {
                $0.id == record.id && $0.revision == record.revision && $0.payload == record.payload
            }
            if !repeated {
                let previous = server.first { $0.id == record.id }
                guard (previous?.revision ?? 0) == record.revision else { throw WeekError("Revision conflict") }
                var saved = record
                saved.revision += 1
                server.removeAll { $0.id == saved.id }
                server.append(saved)
                receipts.append(record)
            }
            try await afterWrite?(record)
            children = server.filter { $0.familyID == (familyID ?? "") }
        }
    }

    @Test func editsKeepTheirOrderAndBlankExtraCardIsIgnored() async throws {
        let store = Storage()
        let draft = ChildSetupDraft()
        draft.prepare(in: store)
        let first = try #require(draft.entries.first)
        #expect(!draft.canSave && !draft.canAdd && !draft.hasUnsavedInput)
        first.name = PersonNameInput(firstName: " ", lastName: "\n")
        #expect(!draft.canSave && !draft.canAdd && !draft.hasUnsavedInput)
        first.name = PersonNameInput(firstName: "  José María  ", lastName: "  O’Connor-López ")
        #expect(draft.canAdd && draft.canSave)
        draft.add()
        let second = try #require(draft.entries.last)
        #expect(draft.canSave && !draft.canAdd && store.children.isEmpty)
        second.name.firstName = " Orla "
        #expect(!draft.canSave && !draft.canAdd)
        draft.edit(first.id)
        first.name.firstName = " José Luis "
        #expect(!draft.canSave && !draft.canAdd && draft.canFinishEditing)
        draft.add()
        #expect(draft.expandedID == first.id)
        draft.finishEditing()
        #expect(draft.expandedID == second.id && second.name.firstName == " Orla ")
        second.name.lastName = "D'Arcy"
        draft.add()
        let blank = try #require(draft.entries.last)
        #expect(draft.canSave && !draft.canAdd)
        blank.name.lastName = "Partial"
        #expect(!draft.canSave && draft.canCancelSibling && !draft.canRemove(blank.id))
        draft.cancelSibling()
        #expect(draft.canSave && draft.canAdd && draft.newEntry == nil && draft.expandedID == nil)
        draft.add()
        #expect(await draft.save(in: store))
        #expect(store.children.map { $0.payload["name"] } == ["José Luis O’Connor-López", "Orla D'Arcy"])
        #expect(store.children.map(\.id) == [first.id, second.id])
        #expect(store.children.allSatisfy { $0.revision == 1 })
        #expect(store.writes.count == 2)
        #expect(!draft.hasUnsavedInput)
    }

    @Test func listingEverettKeepsTheNameAndSavesOnlyTheCompletedChild() async throws {
        let store = Storage()
        let draft = ChildSetupDraft()
        draft.prepare(in: store)
        let everett = try #require(draft.newEntry)
        everett.name = PersonNameInput(firstName: "Everett", lastName: "Sherlund")
        draft.add()
        #expect(draft.listedEntries.map(\.displayName) == ["Everett Sherlund"])
        let sibling = try #require(draft.newEntry)
        #expect(draft.expandedID == sibling.id && sibling.displayName.isEmpty)
        #expect(draft.canSave && !draft.canAdd && draft.canCancelSibling)
        sibling.name.firstName = "June"
        #expect(sibling.isPartial && !draft.canSave && !draft.canAdd)
        draft.cancelSibling()
        #expect(draft.entries.map(\.id) == [everett.id] && draft.expandedID == nil)
        #expect(draft.canAdd && draft.canSave)
        draft.add()
        #expect(draft.newEntry?.displayName == "")
        #expect(await draft.save(in: store))
        #expect(await draft.save(in: store) == false)
        #expect(store.writes.map(\.id) == [everett.id])
        #expect(store.children.map { $0.payload["name"] } == ["Everett Sherlund"])
    }

    @Test(arguments: [true, false])
    func removingLastListedChildRestoresFirstForm(preserveSibling: Bool) throws {
        let draft = ChildSetupDraft()
        draft.prepare(in: Storage())
        let everett = try #require(draft.newEntry)
        everett.name = PersonNameInput(firstName: "Everett", lastName: "Sherlund")
        draft.add()
        draft.newEntry?.name.firstName = "Paige"
        if !preserveSibling { draft.cancelSibling() }
        draft.edit(everett.id)
        #expect(draft.canRemove(everett.id))
        draft.remove(everett.id)
        let first = try #require(draft.newEntry)
        #expect(draft.listedEntries.isEmpty && draft.entries.count == 1)
        #expect(draft.expandedID == first.id && !draft.canCancelSibling)
        #expect(first.name.firstName == (preserveSibling ? "Paige" : ""))
        #expect(!draft.canSave && !draft.canAdd)
    }

    @Test func lostResponseRetriesSameOperationBeforeApplyingANewSpelling() async throws {
        let store = Storage()
        let draft = ChildSetupDraft()
        draft.prepare(in: store)
        let first = try #require(draft.entries.first)
        first.name = PersonNameInput(firstName: "Amara", lastName: "Lyons")
        draft.add()
        let second = try #require(draft.entries.last)
        second.name = PersonNameInput(firstName: "Avery", lastName: "Lyons")
        store.afterWrite = { record in
            if record.id == second.id {
                store.afterWrite = nil
                throw WeekError("Lost response")
            }
        }
        #expect(await draft.save(in: store) == false)
        #expect(draft.error == "Lost response")
        #expect(draft.entries.map(\.displayName) == ["Amara Lyons", "Avery Lyons"])
        let attempted = try #require(store.writes.last)
        second.name.firstName = "Averie"
        #expect(await draft.save(in: store))
        #expect(store.writes.count == 4)
        #expect(store.writes[2] == attempted)
        #expect(store.writes[3].id == attempted.id && store.writes[3].revision == 1)
        #expect(store.children.count == 2)
        #expect(store.children.first { $0.id == second.id }?.payload["firstName"] == "Averie")
        #expect(store.children.first { $0.id == first.id }?.revision == 1)
    }

    @Test func repeatSubmissionAndDiscardDoNotDuplicateOrDeleteChildren() async throws {
        let store = Storage()
        let draft = ChildSetupDraft()
        draft.prepare(in: store)
        let first = try #require(draft.entries.first)
        first.name = PersonNameInput(firstName: "Ann", lastName: "Lee")
        store.afterWrite = { _ in
            #expect(draft.saving)
            #expect(await draft.save(in: store) == false)
        }
        #expect(await draft.save(in: store))
        #expect(await draft.save(in: store) == false)
        #expect(store.writes.count == 1)
        draft.prepare(in: store)
        let saved = try #require(draft.entries.first)
        #expect(!draft.canRemove(saved.id) && draft.expandedID == nil)
        draft.edit(saved.id)
        saved.name.firstName = "Anne"
        draft.add()
        draft.entries.last?.name.firstName = "Toby"
        draft.discard(in: store)
        #expect(draft.entries.map(\.displayName) == ["Ann Lee"])
        #expect(store.children.first?.payload["name"] == "Ann Lee")
        #expect(!draft.hasUnsavedInput && draft.canSave)
    }

    @Test func sessionChangesStopSubsequentWritesAndImportCreatesNewIdentity() async throws {
        let store = Storage()
        let draft = ChildSetupDraft()
        draft.prepare(in: store)
        var localChild = FamilyRecord(kind: "child", payload: ["firstName": "Sam", "lastName": "Lee", "name": "Sam Lee"])
        localChild.revision = 1
        draft.importProfile(localChild)
        #expect(draft.entries.first?.id != localChild.id)
        #expect(store.writes.isEmpty && draft.hasUnsavedInput)
        draft.add()
        draft.entries.last?.name = PersonNameInput(firstName: "Lin", lastName: "Lee")
        store.afterWrite = { _ in store.familyID = "family-b"; draft.prepare(in: store) }
        #expect(await draft.save(in: store) == false)
        #expect(store.writes.count == 1 && store.writes[0].familyID == "family-a")
        #expect(draft.entries.count == 1 && draft.entries.first?.displayName == "")
        #expect(!draft.canSave)
    }

    @Test func importingAProfilePreservesTheUnfinishedSibling() throws {
        let draft = ChildSetupDraft()
        draft.prepare(in: Storage())
        let first = try #require(draft.newEntry)
        first.name = PersonNameInput(firstName: "Sam", lastName: "Lee")
        draft.add()
        let sibling = try #require(draft.newEntry)
        sibling.name.firstName = "Toby"
        let profile = FamilyRecord(kind: "child", payload: ["firstName": "Lin", "lastName": "Lee", "name": "Lin Lee"])
        draft.importProfile(profile)
        #expect(draft.listedEntries.map(\.displayName) == ["Sam Lee", "Lin Lee"])
        #expect(draft.canFinishEditing && !draft.canSave && !draft.canAdd)
        draft.finishEditing()
        #expect(draft.expandedID == sibling.id && sibling.name.firstName == "Toby")
        sibling.name.lastName = "Lee"
        #expect(draft.canSave && draft.canAdd)
    }

    @Test func validationPrecedesWritesAndLegacyProfilesCanContinue() async throws {
        let store = Storage()
        var legacy = FamilyRecord(kind: "child", payload: ["name": "Everett"])
        legacy.revision = 1
        store.children = [legacy]
        let draft = ChildSetupDraft()
        draft.prepare(in: store)
        #expect(draft.canSave && !draft.hasUnsavedInput)
        #expect(await draft.save(in: store))
        #expect(store.writes.isEmpty)
        draft.prepare(in: store)
        draft.add()
        draft.entries.last?.name = PersonNameInput(firstName: "Jo", lastName: "Reed")
        draft.add()
        draft.entries.last?.name = PersonNameInput(firstName: " jo ", lastName: "reed")
        #expect(await draft.save(in: store) == false)
        #expect(store.writes.isEmpty)
        #expect(draft.error?.contains("already") == true)
    }

    @Test func concurrentParentEditRequiresReviewBeforeReplacement() async throws {
        let store = Storage()
        let draft = ChildSetupDraft()
        draft.prepare(in: store)
        let child = try #require(draft.entries.first)
        child.name = PersonNameInput(firstName: "Jay", lastName: "Ford")
        #expect(await draft.save(in: store))
        draft.prepare(in: store)
        let editing = try #require(draft.entries.first)
        editing.name.firstName = "Jaye"
        var changed = try #require(store.children.first)
        changed.payload["name"] = "Jai Ford"
        changed.payload["firstName"] = "Jai"
        try await store.save(changed)
        #expect(await draft.save(in: store) == false)
        #expect(draft.error == "Jai’s profile changed. Review the name and try again.")
        #expect(editing.displayName == "Jaye Ford")
        #expect(store.children.first?.revision == 2)
        #expect(await draft.save(in: store))
        #expect(store.children.first?.revision == 3)
        #expect(store.children.first?.payload["name"] == "Jaye Ford")
    }
}

#if THEIRWEEK_POSTGREST_INTEGRATION && THEIRWEEK_AVATAR_WIRE && DEBUG && targetEnvironment(simulator)
@MainActor
struct NativeParentAvatarIntegrationTests {
    @Test func twoParentsShareConfirmedPhotoChanges() async throws {
        let file = URL.cachesDirectory.appending(path: "TheirWeekParentAvatarFixture.json")
        let bytes = try Data(contentsOf: file)
        try FileManager.default.removeItem(at: file)
        let fixture = try JSONDecoder().decode(NativeBackendIntegrationTests.Fixture.self, from: bytes)
        let patrick = try fixture.store(fixture.parent)
        let alexis = try fixture.store(fixture.coparent)
        let outsider = try fixture.store(fixture.outsider)
        for store in [patrick, alexis, outsider] { await store.refresh() }
        try #require(patrick.familyID == fixture.familyID && alexis.familyID == fixture.familyID)
        try #require(outsider.familyID == nil)
        let scope = alexis.parentPhotoScope
        let owner = scope.ownerID
        if alexis.hasOwnParentPhoto {
            try await alexis.setParentPhoto(nil, scope: scope, operationID: UUID(), expectedRevision: alexis.ownPhotoRevision)
        }
        let first = try await PhotoPreparation.prepareAvatar(file: ParentAvatarPhotoTests.source())
        let second = try await PhotoPreparation.prepareAvatar(file: ParentAvatarPhotoTests.source(reversed: true))
        let firstID = UUID(), startingRevision = alexis.ownPhotoRevision
        try await alexis.setParentPhoto(first, scope: scope, operationID: firstID, expectedRevision: startingRevision)
        let revision = try #require(alexis.ownPhotoRevision)
        try await alexis.setParentPhoto(first, scope: scope, operationID: firstID, expectedRevision: startingRevision)
        #expect(alexis.ownPhotoRevision == revision)
        await patrick.refresh()
        let firstImage = try #require(alexis.parentPhoto(for: owner)?.pngData())
        #expect(patrick.parentPhoto(for: owner)?.pngData() == firstImage)
        #expect(patrick.parentPhoto(for: patrick.accountID) == nil)
        #expect(outsider.parentPhoto(for: owner) == nil)
        let path = "/storage/v1/object/authenticated/parent-avatars/\(owner.lowercased())/\(revision.lowercased()).jpg"
        let outsiderBackend = try #require(outsider.backend)
        await #expect(throws: BackendError.self) { try await outsiderBackend.request(path) }

        let client = try #require(alexis.backend)
        _ = try await client.request("/fixture/fail-next-upload", method: "POST")
        let replacement = UUID()
        await #expect(throws: BackendError.self) {
            try await alexis.setParentPhoto(second, scope: scope, operationID: replacement, expectedRevision: revision)
        }
        for store in [alexis, patrick] {
            await store.refresh()
            #expect(store.parentPhoto(for: owner)?.pngData() == firstImage)
        }
        try await alexis.setParentPhoto(second, scope: scope, operationID: replacement, expectedRevision: revision)
        await patrick.refresh()
        let newImage = try #require(alexis.parentPhoto(for: owner)?.pngData())
        #expect(newImage != firstImage)
        #expect(patrick.parentPhoto(for: owner)?.pngData() == newImage)

        let relaunched = try fixture.store(fixture.parent)
        await relaunched.refresh()
        #expect(relaunched.parentPhoto(for: owner)?.pngData() == newImage)
        await relaunched.signOut()
        #expect(relaunched.parentPhoto(for: owner) == nil)
        let staleScope = patrick.parentPhotoScope
        await patrick.signOut()
        await #expect(throws: PhotoFailure.self) {
            try await patrick.setParentPhoto(second, scope: staleScope, operationID: UUID(), expectedRevision: nil)
        }

        try await alexis.setParentPhoto(nil, scope: scope, operationID: UUID(), expectedRevision: alexis.ownPhotoRevision)
        let otherParent = try fixture.store(fixture.parent)
        await otherParent.refresh()
        #expect(!alexis.hasOwnParentPhoto && alexis.parentPhoto(for: owner) == nil)
        #expect(otherParent.parentPhoto(for: owner) == nil)
    }
}
#endif
