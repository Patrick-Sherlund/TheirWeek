import Foundation
import Observation
import CryptoKit
import UIKit

private struct FamilySnapshot: Codable {
    let membership: FamilyMember
    let members: [FamilyMember]
    let records: [FamilyRecord]
    let checked: Date
}

private struct IncomingInvite: Codable {
    let code: String
    let received: Date
    var firstName: String?
    var lastName: String?
}

@MainActor @Observable
final class AppStore {
    private(set) var backend: BackendClient?
    private(set) var signInProvider = "apple"
    private(set) var isInteractiveSignIn = false
    enum FamilyResolution { case waiting, ready, unavailable }
    private(set) var familyResolution = FamilyResolution.ready
    enum OrganizerSetupStatus: String, Decodable {
        case eligible
        case requiresEnrollment = "requires_enrollment"
        case creationLimited = "creation_limited"
        case invitationPending = "invitation_pending"
        case existingFamily = "existing_family"
    }
    private(set) var organizerSetupStatus: OrganizerSetupStatus?
    private(set) var parentProfile = ParentProfileState.loading
    @ObservationIgnored private var providerName: PersonNameInput?
    @ObservationIgnored private var profileRequest: UUID?
    @ObservationIgnored private var profileSave: UUID?
    private var authorizationID: UUID?
    private let workspaceDefaults: UserDefaults
    private var workspaceChoice: WorkspaceChoice
    var showsWelcome: Bool { !signedIn && workspaceChoice != .onDevice }

    var isManualFamilyPreview: Bool {
        #if DEBUG && targetEnvironment(simulator)
        return signedIn && DevelopmentFixture.manualSwap != nil
        #else
        return false
        #endif
    }
    var simulatesAccountSignIn: Bool {
        #if DEBUG && targetEnvironment(simulator)
        return DevelopmentFixture.run != nil && ["new", "new-missing-name", "returning", "failure", "cancel"].contains(ProcessInfo.processInfo.environment["TW_TEST_AUTH"] ?? "")
        #else
        return false
        #endif
    }
    var offersAccountSignIn: Bool { backend != nil || simulatesAccountSignIn }
    let homeRequestReads = HomeRequestReads()
    var records: [FamilyRecord] = []
    private(set) var memberships: [FamilyMember] = []
    private(set) var members: [FamilyMember] = []
    private(set) var accountID: String
    private(set) var localCustodyFirstName: String?
    private(set) var familyID: String?
    private(set) var role = "parent"
    private(set) var online = false
    var message: String?
    var lastChecked: Date?
    private(set) var pendingCode = ""
    private(set) var incomingInviteName = PersonNameInput()
    var pendingRequests: [JoinRequest] = []
    var pendingJoinRequest: JoinRequest? { pendingRequests.first { ["pending", "claimed"].contains($0.status) } }
    var notificationToken: String?
    var presentationGeneration = 0
    var custodySetupSaving = false
    private var version: String?
    private var pages: [String:String] = [:]
    private var loadingPages: Set<String> = []
    private var epoch = 0
    private var refreshNumber = 0
    private var lastApplied = 0
    private var parentPhotos: [String: ParentPhotoRendition] = [:]
    #if DEBUG && targetEnvironment(simulator)
    @ObservationIgnored private var deferredWeekFixtureRecords: [FamilyRecord]?
    @ObservationIgnored private var failFirstFixtureSwap = ProcessInfo.processInfo.environment["TW_TEST_FAIL_FIRST_SWAP"] == "1"
    @ObservationIgnored private var failFirstFixtureWithdrawal = ProcessInfo.processInfo.environment["TW_TEST_FAIL_FIRST_WITHDRAWAL"] == "1"
    @ObservationIgnored private var failPhotoReplacement = ProcessInfo.processInfo.environment["TW_TEST_FAIL_PHOTO_REPLACEMENT"] == "1"
    #endif
    var familyZone: TimeZone {
        guard let familyID else { return .current }
        let saved = memberships.first { $0.familyID == familyID }?.zone ?? members.first?.zone
        return saved.flatMap(TimeZone.init(identifier:)) ?? .gmt
    }
    var children: [FamilyRecord] { records.filter { $0.kind == "child" }.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) } }
    var childNames: [String] { children.compactMap { $0.payload["name"] } }
    var signedIn: Bool { accountID != Self.localID }
    static var localID: String { DevelopmentFixture.run ?? "00000000-0000-4000-8000-000000000001" }
    @ObservationIgnored private var legacyHandoffSchema = false
    @ObservationIgnored private var legacyOvernightSchema = false
    private let cache: SnapshotStore?
    @ObservationIgnored lazy var deviceCalendarTransfer = DeviceCalendarTransfer(storage: cache)
    var deviceCalendarSessionGeneration: Int { epoch }
    @ObservationIgnored lazy var coParentInviteBook = CoParentInviteBook(storage: cache)
    private var preferredFamilyKey: String { "activeFamily." + accountID }

    private func selectedMembership(in available: [FamilyMember]) -> FamilyMember? {
        let preferred = UserDefaults.standard.string(forKey: preferredFamilyKey)
        return available.first { $0.familyID == preferred } ?? available.first
    }

    /// This route displays civil dates only. Records still require the ordinary authorized snapshot.
    func calendarMembershipAwaitingSnapshot(for sessionUser: String) -> FamilyMember? {
        guard signedIn, sessionUser == accountID, lastChecked == nil, familyResolution != .ready,
              let current = selectedMembership(in: memberships), current.id == sessionUser, current.role == "parent",
              familyID == nil || familyID == current.familyID else { return nil }
        return current
    }

    #if THEIRWEEK_POSTGREST_INTEGRATION && DEBUG && targetEnvironment(simulator)
    init(fixtureClient: BackendClient, userID: String) {
        workspaceDefaults = AccountSetupPreferences.device
        workspaceChoice = .account
        backend = fixtureClient
        accountID = userID
        let usesReviewStorage = ProcessInfo.processInfo.environment["TW_WIRE_REVIEW"] == "1"
        cache = DevelopmentFixture.run != nil || usesReviewStorage ? try? SnapshotStore() : nil
        role = "pending"
        familyResolution = .waiting
    }
    #endif

    #if DEBUG
    // Reconstruct a pre-upgrade workspace in isolated storage for persistence tests.
    convenience init(legacyDeviceFixture storage: SnapshotStore, defaults: UserDefaults) throws {
        self.init(workspaceDefaults: defaults, snapshotStorage: storage)
        guard !signedIn else { throw WeekError("A legacy device fixture must be signed out.") }
        workspaceChoice = .onDevice
        records = try storage.load("local", as: [FamilyRecord].self) ?? []
    }
    #endif

    init(workspaceDefaults: UserDefaults = AccountSetupPreferences.device, snapshotStorage: SnapshotStore? = nil) {
        self.workspaceDefaults = workspaceDefaults
        let saved = WorkspaceChoice.saved(in: workspaceDefaults)
        let mayRestoreAccount = saved?.allowsAccountRestoration ?? SnapshotStore.existsOnThisInstallation
        let restored = DevelopmentFixture.run == nil && mayRestoreAccount ? SecureSession.read() : nil
        let client = DevelopmentFixture.run == nil ? BackendClient(restoredSession: restored) : nil
        backend = client
        accountID = client == nil ? Self.localID : (restored?.user.id ?? Self.localID)
        signInProvider = restored?.signInProvider ?? "apple"
        // The old on-device preference still identifies recoverable records, but no longer grants entry.
        workspaceChoice = DevelopmentFixture.usesDeviceWorkspace && saved != .welcome ? .onDevice : .welcome
        do { cache = try snapshotStorage ?? SnapshotStore() }
        catch { cache = nil; message = "Local storage is unavailable. Unlock the iPhone and reopen TheirWeek." }
        #if DEBUG && targetEnvironment(simulator)
        if saved?.allowsAccountRestoration != false, let family = DevelopmentFixture.joinedFamily {
            installJoinedFamilyFixture(family: family)
            prepareParentProfile(seed: nil)
            selectWorkspace(.account)
            AccountSetupPreferences.migrateRestoredAccount(accountID)
            observeIncomingHandoffFixture(family: family)
            installLegacyCoParentContactFixtureIfNeeded()
            loadDeviceParentPhotos()
            return
        }
        if saved?.allowsAccountRestoration != false, DevelopmentFixture.run != nil,
           ProcessInfo.processInfo.environment["TW_TEST_ACCOUNT_SETUP"] == "1" {
            accountID = UUID().uuidString.lowercased()
            organizerSetupStatus = .eligible
        }
        #endif
        if signedIn { selectWorkspace(.account) }
        else if saved == nil || saved == .onDevice { selectWorkspace(workspaceChoice) }
        localCustodyFirstName = try? cache?.load("device-parent-first-name", as: String.self)
        if let invite = try? cache?.load("incoming-invite", as: IncomingInvite.self),
           (0..<86400).contains(Date().timeIntervalSince(invite.received)) {
            pendingCode = invite.code
            incomingInviteName = PersonNameInput(firstName: invite.firstName ?? "", lastName: invite.lastName ?? "")
        }
        else { try? cache?.erase("incoming-invite") }
        if !signedIn && !showsWelcome { records = (try? cache?.load("local", as: [FamilyRecord].self)) ?? [] }
        if DevelopmentFixture.skipsSetup && !showsWelcome && !signedIn && records.isEmpty {
            var child = FamilyRecord(kind:"child",payload:["name":"Sam"])
            child.author = accountID
            child.revision = 1
            records = [child]
            #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.environment["TW_TEST_EVENT_SIBLINGS"] == "1" {
                let pineHill = ProcessInfo.processInfo.environment["TW_TEST_SIBLING_STAY"] == "pine-hill"
                let names = ["Everett", pineHill ? "Julan" : "Avery", "Riley"]
                records = names.enumerated().map { offset, name in
                    var sibling = FamilyRecord(kind: "child", payload: [
                        "name": name + " Sherlund", "firstName": name, "lastName": "Sherlund"
                    ])
                    sibling.author = accountID
                    sibling.createdAt = child.createdAt.addingTimeInterval(Double(offset))
                    sibling.revision = 1
                    return sibling
                }
                if pineHill {
                    let contact = CoParentContact(firstName: "Alexis", lastName: "Sherlund")
                    try? coParentInviteBook.save(CoParentInviteDraft(contact: contact), scope: coParentInviteScope)
                    for (index, sibling) in records.enumerated() {
                        var draft = ScheduleDraft(dateKey: "2026-12-01", zoneID: familyZone.identifier)
                        draft.childID = sibling.id
                        draft.pattern = .custom
                        let nights = index == 0 ? [1, 2, 4, 4, 3] : [3, 5, 3, 3]
                        draft.blocks = nights.enumerated().map { CustodyBlock(firstParent: $0.offset.isMultiple(of: 2), days: $0.element) }
                        try? CalendarDraftVault.updateApplied(draft, for: calendarDraftScope)
                    }
                }
            }
            #endif
            try? cache?.save(records,for:"local")
        }
        if signedIn, let snapshot = try? cache?.load(accountID, as: FamilySnapshot.self),
                snapshot.membership.id == accountID, snapshot.membership.role == "parent",
                Self.canReadCachedParent(checked: snapshot.checked) {
            memberships = [snapshot.membership]
            apply(snapshot)
        } else if signedIn {
            role = "pending"
            if backend != nil { familyResolution = .waiting }
        }
        if signedIn {
            AccountSetupPreferences.migrateRestoredAccount(accountID)
            prepareParentProfile(seed: restored?.providerName)
        }
        if !signedIn && !showsWelcome { loadDeviceParentPhotos() }
        #if DEBUG && targetEnvironment(simulator)
        installLegacyCoParentContactFixtureIfNeeded()
        #endif
    }

    #if DEBUG && targetEnvironment(simulator)
    private func installJoinedFamilyFixture(family: String) {
        guard let fixture = UUID(uuidString: family) else { return }
        func fixtureID(_ discriminator: UInt8) -> String {
            var bytes = fixture.uuid
            bytes.15 ^= discriminator
            return UUID(uuid: bytes).uuidString.lowercased()
        }
        func member(_ name: String, _ role: String, id: UInt8, firstName: String? = nil) -> FamilyMember {
            FamilyMember(id: fixtureID(id), memberID: fixtureID(id + 1), familyID: family,
                         name: name, role: role, familyName: "Test family", zone: "America/Chicago", firstName: firstName)
        }
        let calendarPreview = DevelopmentFixture.calendarPreviewMonth != nil
        let stayFixture = ProcessInfo.processInfo.environment["TW_TEST_SIBLING_STAY"]
        let handoffs = stayFixture == "handoffs"
        let handoffCase = ProcessInfo.processInfo.environment["TW_TEST_HANDOFF_CASE"]
        let decemberHandoffs = handoffs && handoffCase?.hasPrefix("december") == true
        let avatarStay = stayFixture == "avatar-stay"
        let eventDates = stayFixture == "event-dates"
        let novemberToday = stayFixture == "november-today" || eventDates
        let swapWeek = stayFixture == "swap-week"
        let requestFixture = stayFixture == "pending-swaps"
        let requestHistory = requestFixture && ProcessInfo.processInfo.environment["TW_TEST_REQUEST_HISTORY"] != nil
        let receiptHeader = requestFixture && ProcessInfo.processInfo.environment["TW_TEST_PENDING_SWAP"] == "receipt-header"
        let monthPicker = requestFixture && ProcessInfo.processInfo.environment["TW_TEST_PENDING_SWAP"] == "month-picker"
        let longSwap = stayFixture == "swap-long-stay"
        let selectedNightTiles = stayFixture == "swap-tiles" || requestFixture || longSwap
        let decemberDay = stayFixture == "december-day"
        let decemberSplit = stayFixture == "december-split" || decemberDay
        let decemberRanges = stayFixture == "december-ranges"
        let personalCalendar = calendarPreview && (handoffs || avatarStay || novemberToday || stayFixture == "four-children" || stayFixture == "split-night" || selectedNightTiles || decemberSplit || decemberRanges)
        let parent: FamilyMember
        let coparent: FamilyMember
        if let local = DevelopmentFixture.manualSwap {
            parent = local.parent
            coparent = local.coParent
        } else if swapWeek {
            parent = member("Dad", "parent", id: 1)
            coparent = member("Mom", "parent", id: 3)
        } else if personalCalendar || DevelopmentFixture.swapFamily {
            // Calendar colors follow stable account IDs for a family with personal names.
            let firstID: UInt8 = fixtureID(1) < fixtureID(3) ? 1 : 3
            let longHeader = ProcessInfo.processInfo.environment["TW_TEST_HOME_CASE"] == "night-swap-header-long-names"
            let parentGiven = longHeader ? "Alexandria Rosemarie" : "Patrick"
            parent = member(parentGiven + " Sherlund", "parent", id: firstID, firstName: parentGiven)
            let longName = requestFixture && ProcessInfo.processInfo.environment["TW_TEST_PENDING_SWAP"] == "long-name"
            let given = longHeader ? "Alexis Madeleine" : (longName ? "Alexandria-Rosemarie" : "Alexis")
            coparent = member(given + " Sherlund", "parent", id: firstID == 1 ? 3 : 1, firstName: given)
        } else {
            parent = member(calendarPreview ? "Mom" : "Alex", "parent", id: 1)
            coparent = member(calendarPreview ? "Dad" : "Jordan", "parent", id: 3)
        }
        let viewer = member(handoffs ? "Morgan" : "Taylor", "viewer", id: 5)
        let soleParent = ProcessInfo.processInfo.environment["TW_TEST_SINGLE_PARENT"] == "1"
        let actingParent = (DevelopmentFixture.swapFamily || avatarStay) && ProcessInfo.processInfo.environment["TW_TEST_SWAP_RECIPIENT"] == "1" ? coparent : parent
        accountID = actingParent.id
        familyID = family
        members = soleParent ? [parent] : [parent, coparent]
        if !soleParent && DevelopmentFixture.manualSwap == nil && handoffCase != "december-christmas" { members.append(viewer) }
        memberships = [actingParent]
        role = parent.role
        online = true
        lastChecked = .now
        if ProcessInfo.processInfo.environment["TW_TEST_FAMILY_VIEWER"] == "1" {
            accountID = viewer.id
            role = viewer.role
            memberships = [viewer]
            members = [viewer]
            records = []
            return
        }
        func row(_ kind: String, _ payload: [String:String], author: String, id: UInt8, revision: Int = 1) -> FamilyRecord {
            var record = FamilyRecord(kind: kind, payload: payload)
            record.id = fixtureID(id)
            record.familyID = family
            record.author = author
            record.revision = revision
            return record
        }
        let weekCase = ProcessInfo.processInfo.environment["TW_TEST_WEEK_CASE"]
        if stayFixture == "weekly-agenda", weekCase == "initial-rotation" || weekCase == "initial-rotation-separate" {
            let separate = weekCase == "initial-rotation-separate"
            let mode: CustodySetupMode = separate ? .separate : .same
            var plans = [String: OrganizerCalendarPlan]()
            for (index, name) in ["Everett", "Elijah"].enumerated() {
                var child = row("child", ["firstName": name, "lastName": "Sherlund", "name": name + " Sherlund"],
                                author: parent.id, id: UInt8(7 + index))
                child.createdAt = Date(timeIntervalSince1970: Double(index))
                records.append(child)
                var cycle = CustodyCycle(pattern: separate && index == 1 ? .weekly : .twoTwoThree, anchor: "2026-11-28",
                                         zoneID: familyZone.identifier, parentA: parent.id, parentB: "co-parent",
                                         startsWithA: true, alternateChoiceA: true, blocks: [], startsAtFirstBlock: true)
                plans[child.id] = OrganizerCalendarPlan(cycle: cycle, setupMode: mode)
                cycle.parentB = coparent.id
                guard let encoded = try? cycle.encoded() else { return }
                let fields = ["type": "cycle", "status": "pending", "child": child.id, "start": cycle.anchor,
                              "cycle": encoded, "title": cycle.pattern.rawValue, "baseRevision": "0",
                              "proposer": parent.id, "recipient": coparent.id, "custodySetupMode": mode.rawValue]
                var proposal = row("proposal", fields, author: parent.id, id: UInt8(12 + index))
                proposal.initialRotationReviewID = fixtureID(separate ? UInt8(60 + index) : 60)
                proposal.custodySetupID = fixtureID(60)
                records.append(proposal)
            }
            var member = actingParent
            member.calendarOrganizer = parent.id
            member.organizerSage = false
            if accountID == parent.id { member.organizerPlans = plans }
            memberships = [member]
            if let saved = try? cache?.load("swap-family", as: [FamilyRecord].self) { records = saved }
            return
        }
        if DevelopmentFixture.swapFamily {
            if let snapshot = try? cache?.load("swap-family", as: [FamilyRecord].self) {
                records = snapshot
                return
            }
            if DevelopmentFixture.manualSwap != nil { return }
        }
        if stayFixture == "weekly-agenda" {
            installWeeklyCalendarFixture(parent: parent, coparent: coparent, makeRecord: row)
            switch ProcessInfo.processInfo.environment["TW_TEST_WEEK_CASE"] {
            case "offline":
                online = false
            case "loading", "unavailable":
                deferredWeekFixtureRecords = records
                records = []
                lastChecked = nil
                familyResolution = .waiting
            default:
                break
            }
            return
        }
        if DevelopmentFixture.swapFamily && !selectedNightTiles && !avatarStay && !eventDates && !handoffs {
            let setup = Date.now
            for (index, name) in ["Everett", "Avery", "Riley"].enumerated() {
                var child = row("child", ["firstName": name, "lastName": "Sherlund", "name": name + " Sherlund"],
                                author: parent.id, id: UInt8(7 + index))
                child.createdAt = setup.addingTimeInterval(Double(index))
                let cycle = CustodyCycle(pattern: swapWeek ? .twoTwoThree : .weekly,
                                         anchor: swapWeek ? "2026-11-23" : "2026-11-05", zoneID: familyZone.identifier,
                                         parentA: parent.id, parentB: coparent.id, startsWithA: index < 2,
                                         alternateChoiceA: true, blocks: [], handoffMinute: nil, startsAtFirstBlock: true)
                guard let encoded = try? cycle.encoded() else { return }
                records.append(child)
                records.append(row("proposal", ["type": "cycle", "status": "approved", "child": child.id,
                                                "start": cycle.anchor, "cycle": encoded, "proposer": parent.id,
                                                "baseRevision": String(index)], author: parent.id, id: UInt8(10 + index), revision: 2))
            }
            return
        }
        if personalCalendar {
            let names: [String]
            if handoffs && handoffCase == "single" { names = ["Everett"] }
            else if decemberRanges { names = ["Everett", "Julan"] }
            else if decemberSplit { names = ["Everett", "Julio"] }
            else { names = ["Everett", "Elijah", "Jordon", "Julio"] }
            let setup = Date.now
            let receiptFixture = requestFixture ? ProcessInfo.processInfo.environment["TW_TEST_ACCEPTED_CYCLE"] : nil
            for (index, name) in names.enumerated() {
                let recurringReceipt = receiptFixture == "1" && index == 0
                var cycle = CustodyCycle(pattern: .twoTwoThree, anchor: "2026-11-25", zoneID: familyZone.identifier,
                                         parentA: parent.id, parentB: coparent.id, startsWithA: !avatarStay, alternateChoiceA: true,
                                         blocks: [], handoffMinute: 9 * 60, startsAtFirstBlock: selectedNightTiles ? nil : true)
                // These two portrait scenarios explicitly record the Friday collector.
                if avatarStay { cycle.handlingParentID = parent.id }
                if stayFixture == "four-children" { cycle.handlingParentID = coparent.id }
                if avatarStay, name == "Julio", ProcessInfo.processInfo.environment["TW_TEST_LATER_HANDOFF"] == "1" {
                    cycle.handoffMinute = 10 * 60
                }
                if handoffs {
                    cycle.anchor = "2026-11-23"
                    cycle.pattern = .custom
                    cycle.startsAtFirstBlock = true
                    let reverse = handoffCase == "opposite" && index >= 2
                    cycle.startsWithA = !reverse
                    cycle.blocks = [2, 2, 2, 2].enumerated().map {
                        CustodyBlock(firstParent: $0.offset.isMultiple(of: 2) != reverse, days: $0.element)
                    }
                    cycle.handlingParentID = handoffCase == "opposite" ? nil : parent.id
                    let afternoon = handoffCase == "split" && index >= 2
                    cycle.handoffMinute = afternoon ? 15 * 60 : 9 * 60
                    cycle.handoffLocation = afternoon || handoffCase == "opposite" ? "Library" : "Alexis’s home"
                    if decemberHandoffs {
                        cycle.anchor = "2026-11-30"
                        cycle.pattern = .twoTwoThree
                        cycle.handlingParentID = nil
                        cycle.blocks = []
                        cycle.handoffLocation = handoffCase == "december-places" ? (index >= 2 ? "School entrance" : "Library") : nil
                        if handoffCase == "december-christmas-dropoff" { cycle.handlingParentID = parent.id }
                        if handoffCase == "december-none" {
                            cycle.pattern = .custom
                            cycle.blocks = [CustodyBlock(firstParent: true, days: 7)]
                        }
                    }
                } else if longSwap {
                    cycle.pattern = .custom
                    cycle.startsAtFirstBlock = true
                    cycle.blocks = [CustodyBlock(firstParent: true, days: 12), CustodyBlock(firstParent: false, days: 21)]
                } else if receiptHeader || monthPicker {
                    cycle.anchor = "2026-11-23"
                    cycle.pattern = .custom
                    cycle.blocks = [2, 2, 2, 5, 7, 3].enumerated().map {
                        CustodyBlock(firstParent: $0.offset.isMultiple(of: 2), days: $0.element)
                    }
                    if monthPicker { cycle.handoffMinute = 18 * 60 }
                } else if novemberToday {
                    cycle.anchor = "2026-10-19"
                    cycle.startsWithA = false
                } else if recurringReceipt {
                    cycle.anchor = "2026-11-30"
                    cycle.startsAtFirstBlock = true
                } else if receiptFixture == "months" {
                    if name == "Elijah" { cycle.anchor = "2026-12-01" }
                    if name == "Julio" {
                        cycle.anchor = "2026-11-30"
                        cycle.pattern = .custom
                        cycle.blocks = [CustodyBlock(firstParent: true, days: 1), CustodyBlock(firstParent: false, days: 2)]
                    }
                } else if requestFixture && ProcessInfo.processInfo.environment["TW_TEST_PENDING_SWAP"] == "scattered" {
                    cycle.pattern = .custom
                    cycle.startsAtFirstBlock = true
                    cycle.blocks = [6, 8, 9, 7].enumerated().map { CustodyBlock(firstParent: $0.offset.isMultiple(of: 2), days: $0.element) }
                } else if decemberSplit {
                    cycle.anchor = "2026-12-01"
                    cycle.pattern = .custom
                    cycle.handoffMinute = decemberDay ? 9 * 60 : nil
                    let startsWithFullWeek = decemberDay ? index == 1 : index == 0
                    let lengths = startsWithFullWeek ? [7, 3, 4] : [1, 7, 2, 4]
                    cycle.blocks = lengths.enumerated().map { CustodyBlock(firstParent: $0.offset.isMultiple(of: 2), days: $0.element) }
                } else if decemberRanges {
                    cycle.pattern = .custom
                    cycle.anchor = index == 0 ? "2026-11-29" : "2026-12-01"
                    cycle.blocks = [CustodyBlock(firstParent: true, days: 3), CustodyBlock(firstParent: false, days: 3)]
                    cycle.initialPickupMinute = index == 0 ? 8 * 60 : 10 * 60
                    cycle.initialPickupLocation = index == 0 ? "North Library" : "South Library"
                    cycle.handoffMinute = index == 0 ? 9 * 60 : 16 * 60
                    cycle.handoffLocation = index == 0 ? "School entrance" : "Community center"
                }
                // Give Stay navigation fixtures an ordinary incoming transfer on the reference date.
                if ProcessInfo.processInfo.environment["TW_TEST_STAY_VIA_HANDOFF"] == "1",
                   let anchor = cycle.days.date(cycle.anchor) {
                    cycle.anchor = cycle.days.key(cycle.days.adding(-cycle.cycleLength, to: anchor))
                }
                guard let encoded = try? cycle.encoded() else { return }
                var child = row("child", ["name": name + " Sherlund", "firstName": name, "lastName": "Sherlund"],
                                author: parent.id, id: UInt8(7 + index))
                child.createdAt = setup.addingTimeInterval(Double(index))
                let sender = recurringReceipt || receiptFixture == "months" || requestHistory ? parent : coparent
                var approved = row("proposal", ["type": "cycle", "status": "approved", "cycle": encoded,
                                   "start": cycle.anchor, "child": child.id, "proposer": sender.id, "baseRevision": String(index)],
                                   author: sender.id, id: UInt8(11 + index), revision: 2)
                if handoffs {
                    var previous = cycle
                    previous.pattern = .twoTwoThree
                    previous.anchor = "2026-10-19"
                    previous.startsWithA = false
                    previous.blocks = []
                    if let rotation = try? previous.encoded() {
                        var agreement = row("proposal", ["type": "cycle", "status": "approved", "cycle": rotation,
                            "start": previous.anchor, "child": child.id, "proposer": parent.id, "baseRevision": String(index)],
                            author: parent.id, id: UInt8(45 + index), revision: 2)
                        agreement.createdAt = setup.addingTimeInterval(-86_400 * 30)
                        agreement.custodySetupID = fixtureID(60)
                        records.append(agreement)
                    }
                    approved.payload["baseRevision"] = String(names.count + index)
                    // December reproduces separately approved child records without a shared setup ID.
                    if !decemberHandoffs {
                        approved.custodySetupID = fixtureID(handoffCase == "split" && index >= 2 ? 62 : 61)
                    }
                }
                if requestHistory {
                    let resolved = ["2026-11-25T16:00:00Z", "2026-10-21T13:00:00Z", "2026-10-21T17:00:00Z", "2026-09-10T18:00:00Z"]
                    if let decision = try? Date(resolved[index], strategy: .iso8601) {
                        approved.resolvedAt = decision
                        approved.createdAt = decision.addingTimeInterval(-86_400)
                    }
                }
                records.append(contentsOf: [child, approved])
                let differentNights: [(String, String, String)]
                if handoffs && handoffCase == "split-date" && index == 1 {
                    differentNights = [
                        ("2026-11-04", "2026-11-05", coparent.id), ("2026-11-10", "2026-11-10", coparent.id),
                        ("2026-11-11", "2026-11-11", parent.id), ("2026-11-18", "2026-11-19", coparent.id),
                        ("2026-11-24", "2026-11-24", coparent.id), ("2026-11-28", "2026-11-28", coparent.id)
                    ]
                } else if handoffs && handoffCase == "december-christmas-split" && name == "Julio" {
                    differentNights = [("2026-12-26", "2026-12-26", parent.id), ("2026-12-27", "2026-12-27", coparent.id)]
                } else {
                    differentNights = []
                }
                for (offset, night) in differentNights.enumerated() {
                    records.append(row("proposal", ["type": "exception", "status": "approved", "start": night.0,
                        "end": night.1, "child": child.id, "replacement": night.2, "proposer": parent.id,
                        "baseRevision": String(names.count * 2 + offset)], author: parent.id, id: UInt8(70 + offset), revision: 2))
                }
                if eventDates {
                    records.append(row("proposal", ["type": "exception", "status": "approved", "start": "2026-11-29",
                        "end": "2026-11-29", "child": child.id, "replacement": coparent.id,
                        "proposer": parent.id, "baseRevision": "4"], author: parent.id, id: UInt8(20 + index), revision: 2))
                }
                if monthPicker {
                    // November's earlier dates have a local rotation. The shared agreement starts on the 23rd.
                    for caregiver in [parent, coparent] {
                        var history = ScheduleDraft(dateKey: "2026-10-19", zoneID: familyZone.identifier, childID: child.id)
                        history.startsWithA = caregiver.id == coparent.id
                        try? CalendarDraftVault.updateApplied(history, for: caregiver.id + "|" + family)
                    }
                }
            }
            if handoffs {
                var school = CalendarEventValue(date: "2026-11-20")
                school.title = "School pickup"
                school.location = handoffCase?.hasPrefix("december-christmas") == true ? "House" : "School entrance"
                school.childIDs = children.map(\.id)
                records.append(row("event", school.payload, author: parent.id, id: 40))
                if handoffCase == "errand" {
                    records.append(row("proposal", ["type": "pickup", "status": "approved", "child": fixtureID(7),
                        "start": "2026-11-28", "pickupMinute": "840", "location": "South Library",
                        "replacement": parent.id, "proposer": coparent.id, "baseRevision": String(names.count * 2)],
                        author: coparent.id, id: 41, revision: 2))
                }
            }
            if requestFixture {
                let env = ProcessInfo.processInfo.environment
                let ids = children.map(\.id)
                if requestHistory {
                    func resolved(_ fields: [String: String], child: String, id: UInt8, on timestamp: String) {
                        guard let decision = try? Date(timestamp, strategy: .iso8601) else { return }
                        var payload = fields
                        payload["child"] = child
                        payload["proposer"] = parent.id
                        payload["recipient"] = coparent.id
                        var proposal = row("proposal", payload, author: parent.id, id: id, revision: 2)
                        proposal.createdAt = decision.addingTimeInterval(-86_400)
                        proposal.resolvedAt = decision
                        records.append(proposal)
                    }
                    let swaps: [(UInt8, String, String, SwapNights)] = [
                        (40, "withdrawn", "2026-11-28T04:20:00Z", .init(taking: ["2026-11-25", "2026-11-26", "2026-11-29"], giving: ["2026-11-23", "2026-11-27", "2026-11-28"])),
                        (41, "withdrawn", "2026-11-27T17:00:00Z", .init(taking: ["2026-11-25", "2026-11-26", "2026-11-29", "2026-12-11", "2026-12-12", "2026-12-13"], giving: ["2026-11-23", "2026-11-24", "2026-11-27", "2026-12-04", "2026-12-05", "2026-12-06"])),
                        (42, "approved", "2026-11-25T20:00:00Z", .init(taking: ["2026-12-02", "2026-12-03"], giving: ["2026-12-04", "2026-12-05"]))
                    ]
                    for (id, status, date, nights) in swaps {
                        guard var fields = try? nights.fields(takerID: parent.id, otherID: coparent.id),
                              let encoded = try? JSONEncoder().encode(ids) else { continue }
                        fields["type"] = "swap"
                        fields["status"] = status
                        fields["childIDs"] = String(decoding: encoded, as: UTF8.self)
                        resolved(fields, child: ids[0], id: id, on: date)
                    }
                    resolved(["type": "pickup", "status": "declined", "start": "2026-10-25", "pickupMinute": "540", "replacement": parent.id],
                             child: ids[1], id: 43, on: "2026-10-21T19:00:00Z")
                    resolved(["type": "exception", "status": "declined", "start": "2026-09-20", "end": "2026-09-20", "replacement": parent.id],
                             child: ids[0], id: 44, on: "2026-09-10T19:00:00Z")
                    if env["TW_TEST_REQUEST_HISTORY"] == "undated" {
                        let legacy = row("proposal", ["type": "pickup", "status": "withdrawn", "start": "2026-10-29", "child": ids[3],
                                                      "proposer": parent.id, "recipient": coparent.id], author: parent.id, id: 45, revision: 2)
                        records.append(legacy)
                    }
                }
                let common = ["proposer": parent.id, "recipient": coparent.id, "child": ids[0], "status": "pending",
                              "submittedAt": "2026-11-25T18:00:00Z", "baseRevision": String(approvedRevision)]
                if let sample = env["TW_TEST_PENDING_SWAP"] {
                    let nights: SwapNights
                    switch sample {
                    case "month-picker":
                        nights = SwapNights(taking: ["2026-12-02"], giving: ["2026-11-24"])
                    case "gaps": nights = SwapNights(taking: ["2026-11-27", "2026-12-02"], giving: ["2026-11-25", "2026-12-04"])
                    case "unequal": nights = SwapNights(taking: ["2026-11-27", "2026-11-28"], giving: ["2026-11-25"])
                    case "receipt-header":
                        nights = SwapNights(taking: ["2026-11-25", "2026-11-26", "2026-11-29", "2026-12-11", "2026-12-12", "2026-12-13"],
                                            giving: ["2026-11-23", "2026-11-24", "2026-11-27", "2026-12-04", "2026-12-05", "2026-12-06"])
                    case "ten":
                        nights = SwapNights(taking: ["2026-11-27", "2026-11-28", "2026-11-29", "2026-12-02", "2026-12-03"],
                                            giving: ["2026-11-25", "2026-11-26", "2026-12-04", "2026-12-05", "2026-12-06"])
                    case "scattered":
                        nights = SwapNights(taking: ["2026-12-01", "2026-12-18"], giving: ["2026-11-25", "2026-12-09"])
                    default: nights = SwapNights(taking: ["2026-11-27", "2026-11-28"], giving: ["2026-11-25", "2026-11-26"])
                    }
                    let affected: [String]
                    switch sample {
                    case "gaps", "month-picker": affected = [ids[0]]
                    case "subset": affected = Array(ids.prefix(2))
                    default: affected = ids
                    }
                    if var payload = try? nights.fields(takerID: parent.id, otherID: coparent.id),
                       let encoded = try? JSONEncoder().encode(affected) {
                        payload.merge(common) { _, new in new }
                        if receiptHeader { payload["submittedAt"] = "2026-11-27T18:00:00Z" }
                        if monthPicker { payload["submittedAt"] = "2026-11-23T14:00:00Z" }
                        payload["type"] = "swap"
                        payload["title"] = "Swap days"
                        payload["childIDs"] = String(decoding: encoded, as: UTF8.self)
                        records.append(row("proposal", payload, author: parent.id, id: 31))
                    }
                }
                if let date = env["TW_TEST_PENDING_PICKUP"] {
                    var payload = common
                    let fromAlexis = date == "outgoing-by-alexis"
                    let sender = fromAlexis ? coparent : parent
                    let receiver = fromAlexis ? parent : coparent
                    payload.merge(["type": "pickup", "title": "Pickup change", "start": date == "1" || fromAlexis ? "2026-12-12" : date,
                                   "proposer": sender.id, "recipient": receiver.id, "replacement": coparent.id, "pickupMinute": "540"]) { _, new in new }
                    if requestHistory { payload["child"] = ids[1] }
                    records.append(row("proposal", payload, author: sender.id, id: 32))
                }
            }
            if decemberRanges && ProcessInfo.processInfo.environment["TW_TEST_INDEPENDENT_PICKUP"] == "1" {
                records.append(row("proposal", ["type": "pickup", "status": "approved", "child": fixtureID(8),
                                    "start": "2026-12-01", "pickupMinute": "600", "replacement": parent.id,
                                    "location": "South Library", "baseRevision": "4"],
                                   author: coparent.id, id: 19, revision: 2))
            }
            if stayFixture == "split-night" {
                let exception = row("proposal", ["type": "exception", "status": "approved", "start": "2026-11-26",
                                    "end": "2026-11-26", "child": fixtureID(10), "replacement": coparent.id,
                                    "proposer": parent.id, "baseRevision": "4"], author: parent.id, id: 15, revision: 3)
                records.append(exception)
            }
            if novemberToday && !eventDates {
                var holiday = CalendarEventValue(date: "2026-11-26")
                holiday.title = "Thanksgiving"
                holiday.category = "other"
                holiday.childIDs = children.map(\.id)
                records.append(row("event", holiday.payload, author: parent.id, id: 16))
                if ProcessInfo.processInfo.environment["TW_TEST_SIBLING_SPLIT"] == "1" {
                    records.append(row("proposal", ["type": "exception", "status": "approved", "start": "2026-11-18",
                        "end": "2026-11-18", "child": fixtureID(10), "replacement": coparent.id,
                        "proposer": parent.id, "baseRevision": "4"], author: parent.id, id: 15, revision: 2))
                }
            }
            if novemberToday || stayFixture == "four-children" || avatarStay || requestFixture {
                var breakEvent = CalendarEventValue(date: novemberToday ? "2026-11-23" : "2026-11-25")
                breakEvent.title = "Thanksgiving Break"
                breakEvent.category = "closure"
                breakEvent.endDate = "2026-11-27"
                breakEvent.childIDs = children.map(\.id)
                records.append(row("event", breakEvent.payload, author: parent.id, id: 17))
                if eventDates, ProcessInfo.processInfo.environment["TW_TEST_TWO_NOVEMBER_BREAKS"] == "1" {
                    var secondBreak = CalendarEventValue(date: "2026-11-24")
                    secondBreak.title = "Anotha break"
                    secondBreak.category = "closure"
                    secondBreak.endDate = "2026-11-28"
                    secondBreak.childIDs = breakEvent.childIDs
                    records.append(row("event", secondBreak.payload, author: parent.id, id: 18))
                }
            }
            if stayFixture == "split-night" || decemberSplit {
                let children = records.filter { $0.kind == "child" }.map(\.id)
                var event = CalendarEventValue(date: decemberSplit ? "2026-12-10" : "2026-11-26")
                event.title = decemberSplit ? "Winter concert" : "Thanksgiving"
                event.category = "other"
                event.childIDs = children
                var closure = CalendarEventValue(date: decemberSplit ? "2026-12-09" : "2026-11-23")
                if decemberDay { closure.date = "2026-12-02" }
                closure.title = decemberDay ? "Winter Break" : "School break"
                closure.category = "closure"
                closure.endDate = decemberSplit ? "2026-12-11" : "2026-11-27"
                closure.childIDs = children
                records.append(contentsOf: [row("event", event.payload, author: parent.id, id: 16),
                                            row("event", closure.payload, author: parent.id, id: 17)])
            }
            return
        }
        if calendarPreview {
            let everett = row("child", ["name": "Everett Sherlund", "firstName": "Everett", "lastName": "Sherlund"], author: parent.id, id: 7)
            var avery = row("child", ["name": "Avery Sherlund", "firstName": "Avery", "lastName": "Sherlund"], author: parent.id, id: 8)
            avery.createdAt = everett.createdAt.addingTimeInterval(1)
            var cycle = CustodyCycle(pattern: .custom, anchor: "2026-11-01", zoneID: familyZone.identifier,
                                     parentA: parent.id, parentB: coparent.id, startsWithA: true, alternateChoiceA: true,
                                     blocks: [3, 8, 7, 3, 3, 4, 2].enumerated().map {
                                         CustodyBlock(firstParent: $0.offset.isMultiple(of: 2), days: $0.element)
                                     }, handoffMinute: nil)
            if ProcessInfo.processInfo.environment["TW_TEST_CALENDAR_PICKUP"] == "1" {
                cycle.initialPickupMinute = 9 * 60
                cycle.initialPickupLocation = "Oak Street Library"
            }
            guard let encoded = try? cycle.encoded() else { return }
            let approved = row("proposal", ["type": "cycle", "status": "approved", "cycle": encoded,
                                            "start": cycle.anchor, "child": everett.id, "proposer": coparent.id, "baseRevision": "0"],
                               author: coparent.id, id: 9, revision: 2)
            func event(_ title: String, _ date: String, _ category: String, child: FamilyRecord,
                       id: UInt8, end: String? = nil) -> FamilyRecord {
                var value = CalendarEventValue(date: date)
                value.title = title
                value.category = category
                var payload = value.payload
                payload["child"] = child.id
                payload["endDate"] = end
                return row("event", payload, author: parent.id, id: id)
            }
            records = [everett, avery, approved,
                       event("School conference", "2026-11-10", "school", child: everett, id: 10),
                       event("Soccer practice", "2026-11-19", "other", child: everett, id: 11),
                       event("Class celebration", "2026-11-24", "school", child: everett, id: 12),
                       event("Thanksgiving recess", "2026-11-25", "closure", child: everett, id: 13, end: "2026-11-27"),
                       event("Piano lesson", "2026-11-16", "other", child: avery, id: 14)]
            if stayFixture == "device-time-zone" {
                let localSchedule = ScheduleDraft(dateKey: "2026-11-01", zoneID: "America/Los_Angeles", childID: avery.id)
                try? CalendarDraftVault.updateApplied(localSchedule, for: calendarDraftScope)
            } else if let stayPreview = stayFixture {
                // The first three nights precede this agreement. The November 4 revision
                // records an explicit arrival, then a recurring departure at the other home.
                var agreement = cycle
                agreement.anchor = "2026-11-04"
                agreement.blocks = [8, 7, 3, 3, 4, 5].enumerated().map {
                    CustodyBlock(firstParent: !$0.offset.isMultiple(of: 2), days: $0.element)
                }
                agreement.startsWithA = false
                agreement.initialPickupMinute = 8 * 60
                agreement.initialPickupLocation = "Mom’s home"
                agreement.handoffMinute = 8 * 60
                agreement.handoffLocation = "Dad’s home"
                for (offset, child) in [everett, avery].enumerated() {
                    var rule = agreement
                    if stayPreview == "different-pickups", child.id == avery.id {
                        rule.initialPickupMinute = 8 * 60 + 30
                        rule.initialPickupLocation = "School office"
                    }
                    guard let encoded = try? rule.encoded() else { return }
                    records.append(row("proposal", ["type": "cycle", "status": "approved", "cycle": encoded,
                                        "start": rule.anchor, "child": child.id, "proposer": coparent.id,
                                        "baseRevision": String(offset + 1)], author: coparent.id, id: UInt8(15 + offset), revision: 2))
                }
                var riley = row("child", ["name": "Riley Sherlund", "firstName": "Riley", "lastName": "Sherlund"], author: parent.id, id: 17)
                riley.createdAt = avery.createdAt.addingTimeInterval(1)
                records.append(riley)
                if let sender = ProcessInfo.processInfo.environment["TW_TEST_PENDING_CUSTODY"], ["self", "other"].contains(sender) {
                    let proposer = sender == "self" ? parent.id : coparent.id
                    records.append(row("proposal", ["type": "exception", "status": "pending", "child": avery.id,
                                        "start": "2026-11-09", "end": "2026-11-09", "replacement": parent.id,
                                        "proposer": proposer, "title": "Day change", "baseRevision": String(approvedRevision)],
                                       author: proposer, id: 18))
                }
            }
            return
        }
        let child = row("child", ["name": "Sam"], author: parent.id, id: 7)
        let day = FamilyDay(zone: familyZone).key(.now)
        if let sender = ProcessInfo.processInfo.environment["TW_TEST_PENDING_CUSTODY"], ["self", "other"].contains(sender) {
            let proposer = sender == "self" ? parent.id : coparent.id
            let cycle = CustodyCycle(pattern: .weekly, anchor: day, zoneID: familyZone.identifier,
                                     parentA: parent.id, parentB: coparent.id, startsWithA: false, alternateChoiceA: false,
                                     blocks: [], handoffMinute: 9 * 60, initialPickupMinute: 10 * 60)
            guard let encoded = try? cycle.encoded() else { return }
            records = [child, row("proposal", ["status": "pending", "type": "cycle", "child": child.id,
                                               "start": day, "cycle": encoded, "proposer": proposer, "baseRevision": "0"],
                                  author: proposer, id: 8)]
            return
        }
        let approved = row("proposal", ["status": "approved", "type": "exception", "child": child.id, "start": day, "end": day,
                                        "replacement": parent.id, "proposer": coparent.id, "baseRevision": "0"], author: coparent.id, id: 8, revision: 2)
        let story = row("story", ["status": "published", "caption": "Family photo", "assetID": fixtureID(10),
                                  "publisherID": coparent.id], author: coparent.id, id: 9)
        records = soleParent ? [child] : [child, approved, story]
    }
    #endif

    func receiveInvite(_ raw: String, firstName: String? = nil, lastName: String? = nil) {
        let code = raw.trimmed.uppercased()
        guard code.count == 12, code.allSatisfy({ "ABCDEFGHJKLMNPQRSTUVWXYZ23456789".contains($0) }) else { return }
        if pendingCode != code { cancelAccountAuthorization() }
        let name = PersonNameInput(firstName: firstName?.trimmed ?? "", lastName: lastName?.trimmed ?? "")
        incomingInviteName = name.isValid && !name.displayName.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) ? name : PersonNameInput()
        pendingCode = code
        try? cache?.save(IncomingInvite(code: code, received: .now, firstName: incomingInviteName.firstName,
                                        lastName: incomingInviteName.lastName), for: "incoming-invite")
    }

    func forgetInvite() {
        if !pendingCode.isEmpty { cancelAccountAuthorization() }
        pendingCode = ""
        incomingInviteName = PersonNameInput()
        try? cache?.erase("incoming-invite")
    }

    static func canReadCachedParent(checked: Date, now: Date = Date()) -> Bool {
        (0..<86400).contains(now.timeIntervalSince(checked))
    }

    func rpc(_ command: String, _ parameters: [String: Any] = [:]) async throws -> Data {
        #if DEBUG && targetEnvironment(simulator)
        if simulatesAccountSignIn, signedIn, let family = DevelopmentFixture.run,
           parameters["p_code"] as? String == "ABCDEFGHJK23" {
            if command == "preview_family_invitation" {
                return try JSONEncoder().encode(["kind": "direct", "family_id": family, "family_name": "Test family"])
            }
            if command == "claim_invite" {
                let claimedName = PersonNameInput(firstName: parameters["p_first_name"] as? String ?? "",
                                                  lastName: parameters["p_last_name"] as? String ?? "")
                let member = FamilyMember(id: accountID, memberID: UUID().uuidString.lowercased(),
                                          familyID: family, name: claimedName.displayName,
                                          role: "parent", familyName: "Test family", zone: "America/Chicago",
                                          firstName: claimedName.firstName)
                familyID = family
                memberships = [member]
                members = [member]
                role = member.role
                online = true
                return try JSONEncoder().encode(JoinRequest(id: UUID().uuidString, status: "approved",
                                                            familyID: family, memberID: member.memberID))
            }
        }
        #endif
        guard let backend, signedIn else { throw WeekError("Sign in to share with the family.") }
        return try await backend.request("/rest/v1/rpc/" + command, method: "POST",
                                         body: JSONSerialization.data(withJSONObject: parameters, options: .sortedKeys), for: accountID)
    }

    private func apply(_ snapshot: FamilySnapshot) {
        organizerSetupStatus = nil
        familyID = snapshot.membership.familyID
        role = snapshot.membership.role
        members = snapshot.members
        records = snapshot.records
        lastChecked = snapshot.checked
    }

    var organizerCalendarMembership: FamilyMember? {
        guard signedIn, role == "parent", let familyID else { return nil }
        return memberships.first { $0.familyID == familyID && $0.id == accountID }
            ?? members.first { $0.familyID == familyID && $0.id == accountID }
    }

    func saveOrganizerCalendar(_ schedules: [ScheduleDraft]) async throws {
        guard online, let familyID, let member = organizerCalendarMembership, coParentID == nil else {
            throw WeekError("Reconnect to the family to save its schedule.")
        }
        let plans = Dictionary(uniqueKeysWithValues: schedules.map {
            ($0.childID, OrganizerCalendarPlan(cycle: $0.cycle(parent: accountID, coParent: "co-parent"), setupMode: $0.setupMode))
        })
        let sage = CalendarMonthParent.family(in: self).first { $0.id == accountID }?.isSage ?? false
        #if DEBUG && targetEnvironment(simulator)
        if backend == nil, simulatesAccountSignIn, let cache {
            var saved = member
            saved.calendarOrganizer = accountID
            saved.organizerSage = sage
            saved.organizerPlans = (member.organizerPlans ?? [:]).merging(plans) { _, next in next }
            try cache.save(saved, for: "test-onboarding-membership." + accountID)
            memberships = [saved]
            members = [saved]
            return
        }
        #endif
        func body(_ value: [String: OrganizerCalendarPlan]) throws -> Any {
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
        }
        _ = try await rpc("save_organizer_calendar", ["p_family_id": familyID, "p_plans": try body(plans),
            "p_expected": try body(member.organizerPlans ?? [:]), "p_organizer_sage": sage])
        guard accountID == member.id, self.familyID == familyID else { throw CancellationError() }
        await refresh()
        guard let current = organizerCalendarMembership, current.memberID == member.memberID, online,
              plans.allSatisfy({ current.organizerPlans?[$0.key] == $0.value }) else {
            throw WeekError("Your schedule could not be confirmed. Reconnect and try again.")
        }
    }

    /// A solo organizer's confirmed save is authoritative across phones. Once a
    /// parent joins, device-specific pending edits keep their own review state.
    func appliedCalendarSchedules() throws -> [String: ScheduleDraft] {
        var applied = try CalendarDraftVault.applied(for: calendarDraftScope)
        for (id, plan) in organizerCalendarMembership?.organizerPlans ?? [:] {
            if let device = applied[id], coParentID != nil || device.cycle(parent: accountID, coParent: "co-parent") == plan.cycle && device.setupMode == plan.setupMode {
                continue
            }
            var schedule = ScheduleDraft(cycle: plan.cycle, parentID: accountID, childID: id)
            schedule.setupMode = plan.setupMode
            applied[id] = schedule
        }
        return applied
    }

    private func clearFamily(erase: Bool, preserveSubmittedDrafts: Bool = false) {
        let priorDraftScope = calendarDraftScope
        parentPhotos.removeAll()
        records = []
        members = []
        familyID = nil
        organizerSetupStatus = nil
        version = nil
        pages = [:]
        loadingPages = []
        role = signedIn ? "pending" : "parent"
        lastChecked = nil
        online = false
        presentationGeneration += 1
        if erase {
            try? cache?.erase(accountID)
            CalendarDraftVault.eraseSession(for: priorDraftScope)
            clearUpdatesMedia(preservePending: preserveSubmittedDrafts)
        }
    }

    func background() {
        epoch += 1
        online = false
        if signedIn, familyID == nil, backend != nil {
            organizerSetupStatus = nil
            familyResolution = .waiting
        }
        if signedIn && role != "parent" {
            records = []
            members = []
            pages = [:]
            version = nil
            lastChecked = nil
            presentationGeneration += 1
        }
    }

    func expireLeaseIfNeeded() {
        guard signedIn, let lastChecked else { return }
        let age = Date().timeIntervalSince(lastChecked)
        if age < 0 || age >= (role == "parent" ? 86400 : 60) { epoch += 1; clearFamily(erase: true, preserveSubmittedDrafts: true) }
    }

    func refresh() async {
        guard signedIn, !Task.isCancelled else { return }
        #if DEBUG && targetEnvironment(simulator)
        if let familyID, backend == nil, DevelopmentFixture.joinedFamily == familyID || simulatesAccountSignIn {
            if ProcessInfo.processInfo.environment["TW_TEST_SIBLING_STAY"] == "weekly-agenda" {
                let scenario = ProcessInfo.processInfo.environment["TW_TEST_WEEK_CASE"]
                if scenario == "offline" || scenario == "loading" { return }
                if scenario == "unavailable", familyResolution == .waiting {
                    familyResolution = .unavailable
                    online = false
                    return
                }
                if let deferredWeekFixtureRecords {
                    records = deferredWeekFixtureRecords
                    self.deferredWeekFixtureRecords = nil
                    familyResolution = .ready
                }
            }
            if DevelopmentFixture.swapFamily, let shared = try? cache?.load("swap-family", as: [FamilyRecord].self) {
                records = shared
            }
            online = true
            lastChecked = .now
            return
        }
        #endif
        guard backend != nil else { return }
        if familyResolution == .unavailable { familyResolution = .waiting }
        let scope = epoch
        let user = accountID
        refreshNumber += 1
        let number = refreshNumber
        func canApplyResult() -> Bool {
            !Task.isCancelled && scope == epoch && user == accountID && number >= lastApplied
        }
        do {
            let decoder = JSONDecoder.familyDecoder()
            var available = try decoder.decode([FamilyMember].self, from: await rpc("get_memberships"))
            guard canApplyResult() else { return }
            if available.isEmpty {
                if familyID != nil { clearFamily(erase: true) }
                memberships = []
                PendingUpdates.shared.retainAuthorized([])
                role = "pending"
                let requests = try decoder.decode([JoinRequest].self, from: await rpc("list_my_requests"))
                guard canApplyResult() else { return }
                pendingRequests = requests
                let status: OrganizerSetupStatus?
                if pendingJoinRequest != nil || !pendingCode.isEmpty {
                    status = .invitationPending
                } else {
                    // Membership and join requests were resolved. A failed eligibility lookup
                    // keeps manual invitation review available while organizer setup stays closed.
                    status = try? decoder.decode(OrganizerSetupStatus.self, from: await rpc("organizer_setup_status"))
                    guard canApplyResult() else { return }
                }
                if status == .existingFamily {
                    // A family may have been created or approved after the first membership read.
                    available = try decoder.decode([FamilyMember].self, from: await rpc("get_memberships"))
                    guard canApplyResult() else { return }
                } else {
                    organizerSetupStatus = status
                    familyResolution = .ready
                    lastApplied = number
                    online = status != nil
                    return
                }
            }
            guard let current = selectedMembership(in: available) else {
                throw WeekError("Your family membership changed. Please try again.")
            }
            memberships = available
            PendingUpdates.shared.retainAuthorized(available)
            if let previous = familyID, previous != current.familyID || role != current.role {
                clearFamily(erase: true)
            }
            let parameters: [String: Any] = ["p_family_id":current.familyID]
            struct Window: Decodable {
                let version: String
                let records: [FamilyRecord]?
                let next: [String:String]?
            }
            var knownVersion = version ?? ""
            if current.role == "parent", current.calendarOrganizer != nil {
                do {
                    let data = try await rpc("ensure_initial_rotation_reviews", parameters)
                    let pending = try decoder.decode([FamilyRecord].self, from: data)
                    guard canApplyResult() else { return }
                    // An invitation created by an older build may acquire review provenance
                    // without changing its proposed rotation or the cached record revision.
                    if !pending.allSatisfy({ item in records.contains(where: { $0.id == item.id && $0.revision == item.revision &&
                        $0.initialRotationReviewID == item.initialRotationReviewID }) }) {
                        knownVersion = ""
                    }
                } catch let error as BackendError where error.status == 404 {
                    // A server from before initial reviews still serves the existing calendar window.
                }
            }
            let windowParameters: [String: Any] = ["p_family_id": current.familyID, "p_known_version": knownVersion]
            let windowData: Data
            var legacySchema = false
            var oldOvernightSchema = false
            do {
                var completeWindow = windowParameters
                if legacyOvernightSchema { completeWindow["p_known_version"] = "" }
                windowData = try await rpc("sync_family_window_v4", completeWindow)
            } catch let error as BackendError where error.status == 404 {
                oldOvernightSchema = true
                do {
                    var handoffWindow = windowParameters
                    if legacyHandoffSchema { handoffWindow["p_known_version"] = "" }
                    windowData = try await rpc("sync_family_window_v3", handoffWindow)
                } catch let older as BackendError where older.status == 404 {
                    legacySchema = true
                    do { windowData = try await rpc("sync_family_window_v2", windowParameters) }
                    catch let original as BackendError where original.status == 404 {
                        windowData = try await rpc("sync_family_window", windowParameters)
                    }
                }
            }
            let window = try decoder.decode(Window.self, from: windowData)
            guard canApplyResult() else { return }
            guard let visible = window.records else {
                legacyHandoffSchema = legacySchema
                legacyOvernightSchema = oldOvernightSchema
                lastApplied = number
                online = true
                lastChecked = .now
                await refreshParentPhotos()
                return
            }
            let people: [FamilyMember]
            if current.role == "parent" { people = try decoder.decode([FamilyMember].self, from: await rpc("family_members", parameters)) }
            else { people = [current] }
            guard canApplyResult() else { return }
            lastApplied = number
            legacyHandoffSchema = legacySchema
            legacyOvernightSchema = oldOvernightSchema
            pendingRequests = []
            version = window.version
            pages = window.next ?? [:]
            let snapshot = FamilySnapshot(membership: current, members: people, records: visible, checked: .now)
            familyResolution = .ready
            apply(snapshot)
            pruneUpdatesMedia()
            online = true
            if current.role == "parent" { try cache?.save(snapshot, for: user) }
            else { try cache?.erase(user) }
            await refreshParentPhotos()
        } catch {
            // Replacing a foreground session cancels its URL requests. Only a current lookup
            // that genuinely failed can put the family screen into its retry state.
            guard canApplyResult(), !(error is CancellationError),
                  (error as? URLError)?.code != .cancelled else { return }
            let accessRejected = (error as? BackendError).map { [400, 401, 403].contains($0.status) } ?? false
            let latest = number == refreshNumber
            guard latest || accessRejected else { return }
            lastApplied = number
            online = false
            if accessRejected {
                memberships = []
                clearFamily(erase: true)
                familyResolution = latest ? .unavailable : .waiting
            } else {
                expireLeaseIfNeeded()
                if familyID == nil { organizerSetupStatus = nil }
                if familyID == nil || familyResolution != .ready { familyResolution = .unavailable }
            }
        }
    }

    func recheckOrganizerAccess() async {
        guard signedIn, familyID == nil else { return }
        #if DEBUG && targetEnvironment(simulator)
        if backend == nil, simulatesAccountSignIn {
            if ProcessInfo.processInfo.environment["TW_TEST_ORGANIZER_ELIGIBILITY"] == "enroll-on-retry" {
                organizerSetupStatus = .eligible
            }
            return
        }
        #endif
        familyResolution = .waiting
        await refresh()
    }

    func hasMore(_ kind: String) -> Bool { pages[kind] != nil }

    func loadMore(_ kind: String) async {
        guard let after = pages[kind], let familyID, let version, loadingPages.insert(kind).inserted else { return }
        let scope = epoch
        defer { loadingPages.remove(kind) }
        struct Page: Decodable { let version: String; let records: [FamilyRecord]?; let next: String? }
        do {
            let data = try await rpc("read_history_page",["p_family_id":familyID,"p_after":after,"p_version":version,"p_kind":kind])
            let page = try JSONDecoder.familyDecoder().decode(Page.self,from:data)
            guard scope == epoch, version == self.version, after == pages[kind] else { return }
            guard page.version == version, let extra = page.records else { await refresh(); return }
            let loaded = Set(records.map(\.id))
            records.append(contentsOf:extra.filter { !loaded.contains($0.id) })
            pages[kind] = page.next
        } catch { if scope == epoch { message = error.localizedDescription } }
    }

    func updateFamilyTimeZone(_ zone: String, expecting previous: String, family: String, account: String) async throws {
        guard let backend, signedIn, accountID == account, familyID == family, role == "parent" else {
            throw WeekError("Open the active family to change its calendar time zone.")
        }
        let body = try JSONEncoder().encode(["p_family_id": family, "p_time_zone": zone,
                                             "p_expected_time_zone": previous])
        _ = try await backend.request("/rest/v1/rpc/set_family_time_zone", method: "POST", body: body, for: account)
        guard accountID == account, familyID == family else { throw CancellationError() }
        await refresh()
        guard accountID == account, familyID == family else { throw CancellationError() }
        guard online else { throw WeekError("Time zone saved. Reconnect to refresh the family calendar.") }
    }

    func chooseFamily(_ id: String) async {
        guard memberships.contains(where: { $0.familyID == id }), id != familyID else { return }
        epoch += 1
        clearFamily(erase: true)
        UserDefaults.standard.set(id, forKey: preferredFamilyKey)
        await refresh()
    }

    /// A child submission supplies its durable operation. Other setup actions keep
    /// their pending operation here until the membership has actually loaded.
    func ensureOnboardingFamily(operationID: String? = nil) async throws -> String {
        guard signedIn, case .ready = parentProfile else {
            throw WeekError("Complete your parent profile before continuing setup.")
        }
        guard familyResolution == .ready else { throw WeekError("Check your connection and try again.") }
        guard pendingCode.isEmpty, pendingJoinRequest == nil else {
            throw WeekError("Review your family invitation before continuing setup.")
        }
        let user = accountID
        let scope = epoch
        let zone = TimeZone.current.identifier
        let pendingKey = "pending-family-creation." + (backend?.base.absoluteString ?? "fixture") + "." + user
        let operation: String
        if let operationID {
            operation = operationID
        } else {
            guard let cache else { throw WeekError("Unlock this iPhone and try again.") }
            operation = try cache.load(pendingKey, as: String.self) ?? UUID().uuidString.lowercased()
            try cache.save(operation, for: pendingKey)
        }
        func finish(_ family: String) -> String {
            if operationID == nil, (try? cache?.load(pendingKey, as: String.self)) == operation {
                try? cache?.erase(pendingKey)
            }
            return family
        }
        #if DEBUG && targetEnvironment(simulator)
        if simulatesAccountSignIn, backend == nil, let cache, case .ready(let name) = parentProfile {
            let key = "test-onboarding-membership." + user
            let previous = try cache.load(key, as: FamilyMember.self)
            guard familyID == nil || familyID == previous?.familyID else {
                throw WeekError("Your family changed. Reopen setup in your current family.")
            }
            let member = previous ?? FamilyMember(id: user, memberID: UUID().uuidString.lowercased(),
                familyID: UUID().uuidString.lowercased(), name: name.displayName, role: "parent",
                familyName: "Family calendar", zone: zone, firstName: name.firstName, isSetupOrganizer: true)
            try cache.save(member, for: key)
            if previous == nil, ProcessInfo.processInfo.environment["TW_TEST_LOST_FAMILY_RESPONSE"] == "1" {
                throw URLError(.networkConnectionLost)
            }
            memberships = [member]
            let saved = try cache.load("test-onboarding-records." + member.familyID, as: [FamilyRecord].self) ?? []
            apply(FamilySnapshot(membership: member, members: [member], records: saved, checked: .now))
            online = true
            return finish(member.familyID)
        }
        #endif
        let data = try await rpc("ensure_onboarding_family", ["p_operation_id": operation, "p_time_zone": zone])
        let id = try JSONDecoder().decode(String.self, from: data)
        try Task.checkCancellation()
        guard accountID == user, epoch == scope, pendingCode.isEmpty else { throw CancellationError() }
        await refresh()
        try Task.checkCancellation()
        guard accountID == user, epoch == scope, pendingCode.isEmpty else { throw CancellationError() }
        guard online, familyID == id, role == "parent" else {
            throw WeekError("Couldn’t open your family calendar. Please try again.")
        }
        return finish(id)
    }

    func openJoinedFamily(_ id: String, membershipID: String, for user: String) async throws {
        guard signedIn, accountID == user else { throw WeekError("The signed-in account changed.") }
        // A membership returned by claim_invite may be newer than the cached family list.
        // Select that household before starting the normal authorized snapshot read.
        epoch += 1
        UserDefaults.standard.set(id, forKey: preferredFamilyKey)
        if let familyID, familyID != id { clearFamily(erase: true) }
        await refresh()
        guard accountID == user, online, familyID == id,
              memberships.contains(where: { $0.id == user && $0.familyID == id && $0.memberID == membershipID }) else {
            throw WeekError("Family joined. Try again to load its calendar.")
        }
    }

    func beginAccountAuthorization() -> UUID? {
        guard authorizationID == nil else { return nil }
        let id = UUID()
        authorizationID = id
        return id
    }

    func endAccountAuthorization(_ id: UUID) {
        if authorizationID == id { authorizationID = nil }
    }

    func cancelAccountAuthorization() {
        authorizationID = nil
    }

    func acceptAccountSession(_ session: AuthSession, attempt: UUID) throws {
        try Task.checkCancellation()
        guard authorizationID == attempt, !signedIn, let backend else { throw CancellationError() }
        // Commit credentials and publish their matching account together on the main actor.
        try SecureSession.write(session)
        self.backend = BackendClient(connectedTo: backend, session: session)
        signInProvider = session.signInProvider ?? "apple"
        enterAccount(session.user.id, providerName: session.providerName)
        familyResolution = .waiting
    }

    private func enterAccount(_ user: String, providerName: PersonNameInput? = nil) {
        let carryingContact = coParentInviteBook.hasSignInHandoff(for: coParentInviteScope)
        AccountSetupPreferences.beginAccount(user, carryingContact: carryingContact)
        epoch += 1
        clearFamily(erase: false)
        accountID = user
        isInteractiveSignIn = true
        prepareParentProfile(seed: providerName, freshSignIn: true)
        role = "pending"
        selectWorkspace(.account)
    }

    #if DEBUG && targetEnvironment(simulator)
    func acceptSimulatedAccount(attempt: UUID) throws {
        guard simulatesAccountSignIn, !signedIn, authorizationID == attempt, let family = DevelopmentFixture.run else { throw CancellationError() }
        switch ProcessInfo.processInfo.environment["TW_TEST_AUTH"] {
        case "new", "new-missing-name":
            let fixtureUser = ProcessInfo.processInfo.environment["TW_TEST_AUTH_USER_ID"].flatMap(UUID.init(uuidString:)) ?? UUID()
            enterAccount(fixtureUser.uuidString.lowercased())
            switch ProcessInfo.processInfo.environment["TW_TEST_ORGANIZER_ELIGIBILITY"] {
            case "unenrolled", "enroll-on-retry": organizerSetupStatus = .requiresEnrollment
            case "invitation": organizerSetupStatus = .invitationPending
            case "creation-limited": organizerSetupStatus = .creationLimited
            case "unavailable": organizerSetupStatus = nil
            default: organizerSetupStatus = .eligible
            }
            if let member = try cache?.load("test-onboarding-membership." + accountID, as: FamilyMember.self) {
                memberships = [member]
                let saved = try cache?.load("test-onboarding-records." + member.familyID, as: [FamilyRecord].self) ?? []
                apply(FamilySnapshot(membership: member, members: [member], records: saved, checked: .now))
                online = true
            } else if ProcessInfo.processInfo.environment["TW_TEST_PREVIOUS_JOIN_REQUEST"] == "1" {
                pendingRequests = [JoinRequest(id: UUID().uuidString, status: "declined")]
            }
        case "returning":
            let carryingContact = coParentInviteBook.hasSignInHandoff(for: coParentInviteScope)
            clearFamily(erase: false)
            installJoinedFamilyFixture(family: family)
            isInteractiveSignIn = true
            prepareParentProfile(seed: nil)
            AccountSetupPreferences.beginAccount(accountID, carryingContact: carryingContact)
            selectWorkspace(.account)
        case "cancel": throw CancellationError()
        default: throw URLError(.notConnectedToInternet)
        }
        familyResolution = .ready
    }
    #endif

    func deleteAfterReauthentication(_ session: AuthSession, attempt: UUID? = nil) async throws {
        try Task.checkCancellation()
        if let attempt, authorizationID != attempt { throw CancellationError() }
        guard signedIn, session.user.id == accountID, let backend else {
            throw WeekError("Verify with the account linked to this TheirWeek account.")
        }
        let verified = BackendClient(connectedTo: backend, session: session)
        _ = try await verified.request("/functions/v1/delete-account", method: "POST", body: Data("{}".utf8))
        if accountID == session.user.id { await signOut() }
    }

    private var profileCacheKey: String {
        "parent-profile." + (backend?.base.host ?? "fixture") + "." + accountID
    }

    private func prepareParentProfile(seed: PersonNameInput?, freshSignIn: Bool = false) {
        profileRequest = nil
        profileSave = nil
        if let name = try? cache?.load(profileCacheKey, as: PersonNameInput.self), name.isValid {
            providerName = nil
            parentProfile = freshSignIn ? .loading : .ready(name)
        } else {
            // Apple might supply the name only once. Keep the unresolved suggestion
            // under this account and backend if a save is interrupted by sign-out.
            let pending = try? cache?.load(profileCacheKey + ".pending", as: PersonNameInput.self)
            let given = pending?.firstName.trimmed ?? ""
            let surname = pending?.lastName.trimmed ?? ""
            let hint = PersonNameInput(firstName: given.isEmpty ? seed?.firstName.trimmed ?? "" : given,
                                       lastName: surname.isEmpty ? seed?.lastName.trimmed ?? "" : surname)
            providerName = hint
            if !hint.displayName.isEmpty { try? cache?.save(hint, for: profileCacheKey + ".pending") }
            parentProfile = .loading
        }
    }

    func resolveParentProfile(for account: String) async {
        guard signedIn, account == accountID, profileSave == nil, !Task.isCancelled else { return }
        let request = UUID()
        profileRequest = request
        if parentProfile == .unavailable { parentProfile = .loading }
        var seed = providerName ?? PersonNameInput()
        #if DEBUG && targetEnvironment(simulator)
        if backend == nil, DevelopmentFixture.run != nil {
            if case .ready = parentProfile { return }
            if let saved = try? cache?.load(profileCacheKey, as: PersonNameInput.self), saved.isValid {
                applyParentProfile(saved)
                return
            }
            let environment = ProcessInfo.processInfo.environment
            seed = PersonNameInput(firstName: environment["TW_TEST_PROVIDER_FIRST_NAME"] ??
                                    (environment["TW_TEST_AUTH"] == "new-missing-name" ? "" : "Alex"),
                                   lastName: environment["TW_TEST_PROVIDER_LAST_NAME"] ?? "")
            applyParentProfile(seed)
            return
        }
        #endif
        do {
            let name = try await requestParentProfile("resolve_parent_profile", name: seed, account: account)
            guard !Task.isCancelled, profileRequest == request, accountID == account else { return }
            applyParentProfile(name)
        } catch {
            guard !Task.isCancelled, !(error is CancellationError), (error as? URLError)?.code != .cancelled,
                  profileRequest == request, accountID == account else { return }
            // A previously confirmed, account-scoped name supports the offline family cache.
            if case .ready = parentProfile { return }
            if error is URLError, let cached = try? cache?.load(profileCacheKey, as: PersonNameInput.self), cached.isValid {
                parentProfile = .ready(cached)
                return
            }
            parentProfile = .unavailable
        }
    }

    func saveParentProfile(_ name: PersonNameInput, for account: String) async throws {
        try Task.checkCancellation()
        guard signedIn, accountID == account else { throw CancellationError() }
        guard profileSave == nil else { throw WeekError("Your profile is already being saved.") }
        guard name.isValid, !name.displayName.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { throw WeekError("Enter a first name and use at most 100 characters.") }
        let command: String
        switch parentProfile {
        case .ready: command = "update_parent_profile"
        case .needsName: command = "resolve_parent_profile"
        case .loading, .unavailable: throw WeekError("Load your parent profile and try again.")
        }
        let request = UUID()
        profileRequest = request
        profileSave = request
        defer { if profileSave == request { profileSave = nil } }
        #if DEBUG && targetEnvironment(simulator)
        if backend == nil, DevelopmentFixture.run != nil {
            applyParentProfile(PersonNameInput(firstName: name.firstName.trimmed, lastName: name.lastName.trimmed))
            return
        }
        #endif
        let saved = try await requestParentProfile(command, name: name, account: account)
        try Task.checkCancellation()
        guard accountID == account, profileRequest == request else { throw CancellationError() }
        guard saved.isValid else { throw WeekError("Enter a first name to continue.") }
        applyParentProfile(saved)
    }

    private func requestParentProfile(_ command: String, name: PersonNameInput, account: String) async throws -> PersonNameInput {
        guard let backend, accountID == account else { throw CancellationError() }
        let body = try JSONEncoder().encode(["p_first_name": name.firstName.trimmed, "p_last_name": name.lastName.trimmed])
        let data = try await backend.request("/rest/v1/rpc/" + command, method: "POST", body: body, for: account)
        return try JSONDecoder().decode(PersonNameInput.self, from: data)
    }

    private func applyParentProfile(_ name: PersonNameInput) {
        if name.isValid {
            try? cache?.save(name, for: profileCacheKey)
            try? cache?.erase(profileCacheKey + ".pending")
            providerName = nil
            parentProfile = .ready(name)
        } else {
            try? cache?.erase(profileCacheKey)
            parentProfile = .needsName(name)
        }
    }

    private func selectWorkspace(_ choice: WorkspaceChoice) {
        workspaceDefaults.set(choice.rawValue, forKey: WorkspaceChoice.key)
        workspaceChoice = choice
    }

    func returnToWelcome() {
        guard !signedIn else { return }
        leaveWorkspace()
    }

    private func leaveWorkspace() {
        parentProfile = .loading
        providerName = nil
        profileRequest = nil
        profileSave = nil
        selectWorkspace(.welcome)
        authorizationID = nil
        familyResolution = .ready
        workspaceDefaults.removeObject(forKey: "settings.invitationConnecting")
        forgetInvite()
        PhoneDelegate.pendingAlert = nil
        message = nil
        epoch += 1
    }

    func signOut() async {
        leaveWorkspace()
        guard signedIn else { return }
        AccountSetupPreferences.shared(for: accountID).removeObject(forKey: "setup.returnToInvitation")
        try? coParentInviteBook.clear(account: accountID)
        let installation = Self.installation
        clearFamily(erase: true)
        memberships = []
        pendingRequests = []
        accountID = Self.localID
        isInteractiveSignIn = false
        role = "parent"
        localCustodyFirstName = nil
        await backend?.signOut(installation: installation)
    }

    /// Names describe existing caregiver IDs. A local label never creates a
    /// membership, calendar assignment, or invitation.
    func needsCustodyName(for id: String) -> Bool {
        guard role == "parent" else { return false }
        if id == accountID {
            if !signedIn { return localCustodyFirstName == nil }
            guard let member = members.first(where: { $0.id == id }) else { return false }
            return member.configuredScheduleName == nil
        }
        guard id == "co-parent", coParentID == nil else { return false }
        return (coParentInviteBook.current(coParentInviteScope)?.contact.firstName.trimmed ?? "").isEmpty
    }

    func saveCustodyName(_ input: String, for id: String) async throws {
        let firstName = input.trimmed
        guard !firstName.isEmpty, firstName.unicodeScalars.count <= 100,
              !firstName.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw WeekError("Enter a first name of 100 characters or fewer.")
        }
        guard !["me", "you"].contains(firstName.lowercased()) else { throw WeekError("Enter the name or role the family uses for this parent.") }
        guard needsCustodyName(for: id) else { throw WeekError("This caregiver’s profile has changed. Reopen the schedule to see their name.") }
        if id == accountID, signedIn {
            guard let familyID, online else { throw WeekError("Connect to the family to save the name.") }
            let session = epoch
            let data = try await rpc("set_missing_parent_name", ["p_family_id": familyID, "p_first_name": firstName])
            let updated = try JSONDecoder.familyDecoder().decode(FamilyMember.self, from: data)
            guard session == epoch, updated.familyID == self.familyID, updated.id == accountID else {
                throw WeekError("The active family changed. Open the schedule for this family again.")
            }
            if let index = members.firstIndex(where: { $0.id == id }) { members[index] = updated }
            if let index = memberships.firstIndex(where: { $0.familyID == familyID }) { memberships[index] = updated }
            await refresh()
        } else if id == accountID {
            guard let cache else { throw WeekError("Local storage is unavailable. Unlock the iPhone and try again.") }
            try cache.save(firstName, for: "device-parent-first-name")
            localCustodyFirstName = firstName
        } else {
            let previous = coParentInviteBook.current(coParentInviteScope)
            var contact = previous?.contact ?? CoParentContact()
            contact.firstName = firstName
            let draft = previous?.preparing(contact) ?? CoParentInviteDraft(contact: contact)
            try coParentInviteBook.save(draft, scope: coParentInviteScope)
        }
    }

    private func operationID(_ parameters: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: parameters, options: .sortedKeys)
        let digest = SHA256.hash(data: data).prefix(16).map { String(format:"%02x", $0) }.joined()
        let sizes = [8,4,4,4,12]
        var index = digest.startIndex
        return sizes.map { size in
            let end = digest.index(index, offsetBy:size)
            defer { index = end }
            return String(digest[index..<end])
        }.joined(separator:"-")
    }

    func save(_ record: FamilyRecord) async throws {
        guard !showsWelcome else { throw WeekError("Sign in to make calendar changes.") }
        if record.kind == "proposal" { try requireIndividualScheduleRequest(record) }
        if record.kind == "proposal", record.payload["type"] == "overnight" {
            if legacyOvernightSchema {
                throw WeekError("The family service needs an update before it can save this overnight request.")
            }
            do { try HandoffOvernightChange.validateSize(of: record.payload) }
            catch { throw WeekError("This proposal is too large for one request. Choose fewer nights.") }
        } else if record.kind == "proposal", record.payload["overnightChanges"] != nil {
            if legacyHandoffSchema { throw WeekError("The family service needs an update before it can save a handoff and overnight together. Try again after it updates.") }
            try HandoffOvernightChange.validateSize(of: record.payload)
        }
        // The two-parent simulator fixture persists the same record between test identities.
        // Shared families outside UI tests always use the server's approval transaction.
        var snapshotKey: String? = signedIn ? nil : "local"
        #if DEBUG && targetEnvironment(simulator)
        if signedIn && DevelopmentFixture.swapFamily { snapshotKey = "swap-family" }
        else if simulatesAccountSignIn, backend == nil, let familyID,
                let member = try? cache?.load("test-onboarding-membership." + accountID, as: FamilyMember.self),
                member.familyID == familyID {
            snapshotKey = "test-onboarding-records." + familyID
        }
        #endif
        if let snapshotKey {
            guard let cache else { throw WeekError("Local storage is unavailable.") }
            #if DEBUG && targetEnvironment(simulator)
            if snapshotKey == "swap-family", let latest = try cache.load(snapshotKey, as: [FamilyRecord].self) {
                records = latest
            }
            #endif
            var next = records
            var change = record
            #if DEBUG && targetEnvironment(simulator)
            if snapshotKey == "swap-family", change.kind == "proposal" {
                let existing = records.first { $0.id == change.id }
                guard let prepared = try fixtureProposal(change, existing: existing) else { return }
                if failFirstFixtureSwap, prepared.payload["status"] == "pending", prepared.payload["type"] == "swap" {
                    failFirstFixtureSwap = false
                    throw WeekError(existing == nil ? "The request could not be sent. Try again." : "The changes could not be saved. Try again.")
                }
                if failFirstFixtureWithdrawal, prepared.payload["status"] == "withdrawn" {
                    failFirstFixtureWithdrawal = false
                    throw WeekError("The request could not be withdrawn. Try again.")
                }
                change = prepared
            }
            #endif
            if let index = next.firstIndex(where: { $0.id == change.id }) {
                guard next[index].revision == change.revision else { throw WeekError("This entry changed. Open it again to edit.") }
                if change.kind == "proposal", next[index].payload["status"] == "pending",
                   change.payload["status"].flatMap(ScheduleHistoryOutcome.init(rawValue:)) != nil {
                    change.resolvedAt = DevelopmentFixture.calendarNow
                }
                #if DEBUG && targetEnvironment(simulator)
                if let batch = next[index].fixtureCustodyBatchID, change.payload["status"] == "approved" {
                    for sibling in next.indices where sibling != index && next[sibling].fixtureCustodyBatchID == batch
                        && next[sibling].payload["status"] == "pending" && next[sibling].payload["baseRevision"] == change.payload["baseRevision"] {
                        next[sibling].payload["baseRevision"] = String(approvedRevision + 1)
                        next[sibling].revision += 1
                    }
                }
                #endif
                if change.kind == "story", change.payload["status"] == "published" {
                    change.publishedAt = next[index].payload["status"] == "published" ? next[index].publishedAt : .now
                }
                change.revision += 1
                next[index] = change
            } else {
                guard change.revision == 0 else { throw WeekError("This entry was removed.") }
                change.author = accountID
                if ["meal", "school", "story"].contains(change.kind) {
                    let member = members.first { $0.id == accountID && $0.familyID == familyID }
                    change.authorFirstName = member?.configuredScheduleName ?? (signedIn ? nil : localCustodyFirstName)
                    change.authorDisplayName = FamilyMember.recordedName(member?.name) ?? change.authorFirstName
                    change.authorMembershipID = member?.memberID
                }
                if change.kind == "story", change.payload["status"] == "published" { change.publishedAt = .now }
                change.familyID = familyID ?? change.familyID
                change.revision = 1
                next.append(change)
            }
            try cache.save(next, for: snapshotKey)
            records = next
            return
        }
        try await saveShared(record, recipientMemberships: nil)
    }

    #if DEBUG && targetEnvironment(simulator)
    private func observeIncomingHandoffFixture(family: String) {
        guard DevelopmentFixture.swapFamily,
              ProcessInfo.processInfo.environment["TW_TEST_HANDOFF_PENDING_ON_REFRESH"] == "1" else { return }
        let name = "app.theirweek.test.pending-handoff." + family
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterAddObserver(center, Unmanaged.passUnretained(self).toOpaque(), { center, observer, name, _, _ in
            guard let observer, let name else { return }
            CFNotificationCenterRemoveObserver(center, observer, name, nil)
            let store = Unmanaged<AppStore>.fromOpaque(observer).takeUnretainedValue()
            Task { @MainActor [weak store] in
                guard let store else { return }
                store.stageIncomingHandoffFixture()
                await store.refresh()
            }
        }, name as CFString, nil, .deliverImmediately)
    }

    deinit {
        CFNotificationCenterRemoveEveryObserver(CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque())
    }

    /// Deliver a co-parent's pending change through the regular foreground sync while a draft is open.
    private func stageIncomingHandoffFixture() {
        guard let familyID, let proposer = coParentID, let child = children.first else { return }
        let timeline = CustodyTimeline(records: records, zone: familyZone)
        guard let handoff = timeline.handoffs(on: "2026-11-27", childIDs: [child.id]).first else { return }
        var proposed = handoff.current
        proposed.location = "School entrance"
        guard var payload = try? handoff.proposalFields(proposed: proposed, children: [child.id]) else { return }
        payload["status"] = "pending"
        payload["proposer"] = proposer
        payload["recipient"] = accountID
        payload["baseRevision"] = String(approvedRevision)
        payload["submittedAt"] = DevelopmentFixture.calendarNow.ISO8601Format()
        var request = FamilyRecord(kind: "proposal", payload: payload)
        request.familyID = familyID
        request.author = proposer
        request.revision = 1
        try? cache?.save(records + [request], for: "swap-family")
    }

    // This simulator family uses one atomic snapshot as its transaction boundary.
    // Production writes go through put_record and its family lock.
    private func fixtureProposal(_ draft: FamilyRecord, existing: FamilyRecord?) throws -> FamilyRecord? {
        guard online, role == "parent", let otherParent = coParentID else {
            throw WeekError("Connect a co-parent to send a schedule request.")
        }
        // A fixture participant may have refreshed the shared snapshot since the editor opened.
        try requireIndividualScheduleRequest(draft)
        func terms(_ record: FamilyRecord) -> [String: String] {
            record.payload.filter { !["submittedAt", "recipient"].contains($0.key) }
        }
        let submitting = draft.payload["status"] == "pending"
        var result = draft
        if let existing {
            if existing.confirmsProposalWrite(draft, by: accountID) { return nil }
            guard existing.revision == draft.revision, existing.payload["status"] == "pending" else {
                throw WeekError("This request has changed. Review its current status.")
            }
            let sender = existing.payload["proposer"] ?? existing.author
            if submitting {
                let amendingRotation = draft.payload["type"] == "cycle" && existing.payload["type"] == "cycle" &&
                    draft.payload["child"] == existing.payload["child"]
                let editingSwap = draft.payload["type"] == "swap" && existing.payload["type"] == "swap" &&
                    (existing.payload["recipient"].map { $0 == otherParent } ?? true)
                guard sender != accountID || amendingRotation || editingSwap else { throw WeekError("Only the other parent can counter this request.") }
                if sender != accountID, existing.payload["type"] == "cycle" {
                    result.fixtureCustodyBatchID = nil
                    result.custodySetupID = nil
                }
            } else {
                let status = draft.payload["status"] ?? ""
                guard ["approved", "declined", "withdrawn"].contains(status),
                      (status == "withdrawn") == (sender == accountID),
                      terms(existing).merging(["status": status], uniquingKeysWith: { _, new in new }) == terms(draft)
                else { throw WeekError("This decision is unavailable for this request.") }
                result.payload = existing.payload
                result.payload["status"] = status
            }
        } else if !submitting {
            throw WeekError("This request no longer exists.")
        }
        if submitting {
            guard draft.payload["proposer"] == accountID else { throw WeekError("Open the request from the sender’s account.") }
            let day = FamilyDay(zone: familyZone)
            if let conflict = ScheduleRequestScope.firstOverlap(for: draft, records: records, day: day) {
                throw WeekError("A pending schedule request already includes \(conflict.date). Choose another date.")
            }
            result.payload["recipient"] = otherParent
            let now = DevelopmentFixture.calendarNow
            if let existing, existing.payload["type"] == "swap", draft.payload["type"] == "swap",
               (existing.payload["proposer"] ?? existing.author) == accountID {
                let original = existing.revision == 1 && existing.author == accountID
                result.payload["submittedAt"] = existing.payload["submittedAt"] ?? (original ? existing.createdAt.ISO8601Format() : nil)
            } else {
                result.payload["submittedAt"] = now.ISO8601Format()
            }
            if existing == nil { result.createdAt = now }
        }
        if submitting || draft.payload["status"] == "approved" {
            if draft.payload["type"] == "overnight" {
                guard let plan = OvernightPlan(stored: draft), [accountID, otherParent].contains(plan.caregiverID),
                      Set(plan.childIDs).isSubset(of: Set(children.map(\.id))),
                      submitting == false || existing == nil || existing?.payload["type"] == "overnight" else {
                    throw WeekError("Review the children and proposed caregiver for this request.")
                }
                try CustodyTimeline(records: records, zone: familyZone).validateOvernightRequest(draft, children: children)
                result.payload["baseRevision"] = String(approvedRevision)
                return result
            } else if existing?.payload["type"] == "overnight" {
                throw WeekError("Review the overnight request again.")
            }
            if draft.payload["type"] == "handoff" {
                let selected = Set(ScheduleRequestScope.childIDs(in: draft))
                guard !selected.isEmpty, selected.isSubset(of: Set(children.map(\.id))) else {
                    throw WeekError("The children on this request have changed. Review the handoff again.")
                }
                let counterpart = draft.payload[draft.payload["direction"] == "dropoff" ? "destination" : "source"]
                guard let actor = draft.payload["replacement"], actor != counterpart,
                      members.contains(where: { $0.familyID == familyID && $0.id == actor }) else {
                    throw WeekError("Choose an eligible adult in this family.")
                }
                if let existing, submitting {
                    let previous = ScheduledHandoff.references(in: existing) ?? [:]
                    guard existing.payload["type"] == "handoff",
                          existing.payload["occurrenceDate"] == draft.payload["occurrenceDate"],
                          existing.payload["direction"] == draft.payload["direction"],
                          let refs = ScheduledHandoff.references(in: draft), refs.allSatisfy({ previous[$0.key] == $0.value }) else {
                        throw WeekError("Choose the originally requested handoff for this counterproposal.")
                    }
                }
                try CustodyTimeline(records: records, zone: familyZone).validateHandoffRequest(draft)
                if !submitting, let conflict = ScheduleRequestScope.firstOverlap(for: draft, records: records, day: FamilyDay(zone: familyZone)) {
                    throw WeekError("A pending schedule request already includes \(conflict.date).")
                }
            } else if submitting, existing?.payload["type"] == "handoff" {
                throw WeekError("Choose the originally requested handoff for this counterproposal.")
            }
            guard Int(draft.payload["baseRevision"] ?? "") == approvedRevision else {
                throw WeekError("The approved schedule has changed. Review it before sending a new request.")
            }
        }
        return result
    }

    private func saveFixtureCustodySetup(_ proposals: [FamilyRecord], childIDs: Set<String>,
                                         entireFamily: Bool, operationID: String) throws {
        guard let cache else { throw WeekError("Local storage is unavailable.") }
        if let latest = try cache.load("swap-family", as: [FamilyRecord].self) { records = latest }
        let familyChildren = Set(children.map(\.id))
        guard entireFamily ? childIDs == familyChildren : childIDs.isSubset(of: familyChildren) else {
            throw WeekError("The family changed. Review the children before sending the schedule.")
        }
        var next = records
        for draft in proposals {
            let index = next.firstIndex { $0.id == draft.id }
            let existing = index.map { next[$0] }
            if existing?.fixtureCustodyBatchID == operationID { continue }
            let child = draft.payload["child"] ?? ""
            guard childIDs.contains(child), !next.contains(where: {
                $0.id != draft.id && $0.kind == "proposal" && $0.payload["type"] == "cycle" &&
                $0.payload["child"] == child && $0.payload["status"] == "pending"
            }) else { throw WeekError("Review the pending schedule for this child before sending another.") }
            guard var change = try fixtureProposal(draft, existing: existing) else { continue }
            guard existing != nil || change.revision == 0 else { throw WeekError("This pending schedule has changed.") }
            change.author = existing?.author ?? accountID
            change.familyID = familyID ?? change.familyID
            change.revision += 1
            change.fixtureCustodyBatchID = operationID
            change.custodySetupID = operationID
            if let index { next[index] = change } else { next.append(change) }
        }
        let covered = next.filter {
            $0.kind == "proposal" && $0.payload["type"] == "cycle" && ["approved", "pending"].contains($0.payload["status"])
        }.compactMap { $0.payload["child"] }
        guard childIDs.isSubset(of: Set(covered)) else { throw WeekError("Review each child’s schedule before sending.") }
        if proposals.isEmpty { return }
        for index in next.indices where next[index].fixtureCustodyBatchID != nil && next[index].payload["status"] == "pending" &&
            next[index].payload["proposer"] == accountID && next[index].payload["baseRevision"] == String(approvedRevision) &&
            childIDs.contains(next[index].payload["child"] ?? "") {
            next[index].fixtureCustodyBatchID = operationID
            next[index].custodySetupID = operationID
        }
        try cache.save(next, for: "swap-family")
        records = next
    }
    #endif

    func acceptInitialRotation(_ review: InitialRotationReview) async throws {
        guard signedIn, role == "parent", familyID == review.familyID, accountID == review.recipientID,
              !review.isApproved else { throw WeekError("Only the reviewing parent can agree to this rotation.") }
        if review.confirmsApproval(in: records) { return }
        guard online else { throw WeekError("Connect to the family to agree to this rotation.") }
        guard initialRotationReviews.contains(review) else {
            throw WeekError("The rotation changed. Reopen the review to see the current schedule.")
        }
        #if DEBUG && targetEnvironment(simulator)
        if DevelopmentFixture.swapFamily && backend == nil {
            guard let cache else { throw WeekError("Local storage is unavailable.") }
            var next = try cache.load("swap-family", as: [FamilyRecord].self) ?? records
            if !review.confirmsApproval(in: next) {
                guard InitialRotationReview.groups(in: next, familyID: review.familyID).contains(review) else {
                    throw WeekError("The rotation changed. Reopen the review to see the current schedule.")
                }
                for recordID in review.recordIDs {
                    guard let index = next.firstIndex(where: { $0.id == recordID }) else {
                        throw WeekError("The rotation changed. Reopen the review to see the current schedule.")
                    }
                    let base = next.filter { $0.kind == "proposal" && $0.payload["status"] == "approved" }.count
                    guard next[index].payload["baseRevision"] == String(base) else {
                        throw WeekError("The approved schedule has changed. Reopen the review.")
                    }
                    next[index].payload["status"] = "approved"
                    next[index].resolvedAt = DevelopmentFixture.calendarNow
                    next[index].revision += 1
                    if let batch = next[index].custodySetupID {
                        for sibling in next.indices where next[sibling].custodySetupID == batch &&
                            next[sibling].payload["status"] == "pending" && next[sibling].payload["baseRevision"] == String(base) {
                            next[sibling].payload["baseRevision"] = String(base + 1)
                            next[sibling].revision += 1
                        }
                    }
                }
                try cache.save(next, for: "swap-family")
            }
            records = next
            return
        }
        #endif
        let scope = epoch
        func stillInFamily() -> Bool {
            scope == epoch && familyID == review.familyID && accountID == review.recipientID && role == "parent"
        }
        let committed: [FamilyRecord]
        do {
            let data = try await rpc("accept_initial_rotation_review", [
                "p_family_id": review.familyID, "p_review_id": review.id,
                "p_expected_revisions": review.expectedRevisions
            ])
            committed = try JSONDecoder.familyDecoder().decode([FamilyRecord].self, from: data)
            guard committed.count == review.expectedRevisions.count, review.confirmsApproval(in: committed) else {
                throw WeekError("Couldn’t confirm the complete rotation. Reopen the review and try again.")
            }
        } catch {
            guard stillInFamily() else { throw CancellationError() }
            await refresh()
            guard stillInFamily() else { throw CancellationError() }
            if review.confirmsApproval(in: records) { return }
            throw error
        }
        guard stillInFamily() else { throw CancellationError() }
        let receipt = Dictionary(uniqueKeysWithValues: committed.map { ($0.id, $0) })
        records = records.map { record in
            guard let resolved = receipt[record.id], resolved.revision >= record.revision else { return record }
            return resolved
        }
        lastApplied = refreshNumber + 1
        await refresh()
        guard stillInFamily() else { throw CancellationError() }
    }

    func sendCustodySetup(_ proposals: [FamilyRecord], childIDs: Set<String>, entireFamily: Bool, operationID: String, family: String) async throws {
        let scope = epoch
        guard familyID == family, online, role == "parent" else { throw CancellationError() }
        #if DEBUG && targetEnvironment(simulator)
        if DevelopmentFixture.swapFamily && backend == nil {
            try saveFixtureCustodySetup(proposals, childIDs: childIDs, entireFamily: entireFamily, operationID: operationID)
            return
        }
        #endif
        let items = proposals.map { proposal -> [String: Any] in
            var item: [String: Any] = ["id": proposal.id, "payload": proposal.payload]
            if proposal.revision > 0 { item["expectedRevision"] = proposal.revision }
            return item
        }
        var parameters: [String: Any] = ["p_family_id": family, "p_operation_id": operationID,
                                         "p_child_ids": childIDs.sorted(), "p_proposals": items]
        if !entireFamily { parameters["p_entire_family"] = false }
        let data = try await rpc("submit_custody_setup", parameters)
        let updated = try JSONDecoder.familyDecoder().decode([FamilyRecord].self, from: data)
        guard scope == epoch, family == familyID, role == "parent" else { throw CancellationError() }
        let ids = Set(proposals.map(\.id))
        guard Set(updated.map(\.id)) == ids, updated.count == ids.count else {
            throw WeekError("The schedule receipt was incomplete. Try saving again.")
        }
        records.removeAll { ids.contains($0.id) }
        records.append(contentsOf: updated)
        await refresh()
    }

    func saveQueuedStory(_ record: FamilyRecord, recipientMemberships: [String:String]) async throws {
        guard signedIn, record.kind == "story", record.revision == 0 else { throw PhotoFailure.sessionChanged }
        try await saveShared(record, recipientMemberships: recipientMemberships)
    }

    private func saveShared(_ record: FamilyRecord, recipientMemberships: [String:String]?) async throws {
        guard let familyID, record.familyID.isEmpty || record.familyID == familyID else { throw WeekError("Join a family before sharing this entry.") }
        let scope = epoch
        var parameters: [String: Any] = ["p_family_id":familyID,"p_id":record.id,"p_kind":record.kind,"p_payload":record.payload,"p_recipients":record.recipients.sorted(),"p_expected_revision":record.revision]
        parameters["p_operation_id"] = try operationID(parameters)
        if let recipientMemberships { parameters["p_recipient_memberships"] = recipientMemberships }
        let data: Data
        do {
            data = try await rpc(recipientMemberships == nil ? "put_record" : "create_queued_story", parameters)
        } catch {
            if record.kind == "proposal", scope == epoch, familyID == self.familyID {
                await refresh()
                if scope == epoch, familyID == self.familyID, online,
                   records.contains(where: { $0.confirmsProposalWrite(record, by: accountID) }) {
                    return
                }
            }
            throw error
        }
        let updated = try JSONDecoder.familyDecoder().decode(FamilyRecord.self, from: data)
        guard scope == epoch, familyID == self.familyID else { throw CancellationError() }
        if let index = records.firstIndex(where: { $0.id == updated.id }) {
            if records[index].revision <= updated.revision { records[index] = updated }
        } else { records.append(updated) }
        if updated.kind == "proposal", updated.payload["status"] == "pending" {
            // put_record returned the committed offer. Publish its receipt now,
            // and prevent a family snapshot started before the commit from replacing it.
            lastApplied = refreshNumber + 1
            Task {
                guard scope == epoch, familyID == self.familyID else { return }
                await refresh()
            }
            return
        }
        await refresh()
    }

    func remove(_ record: FamilyRecord) async throws {
        guard !showsWelcome else { throw WeekError("Sign in to make calendar changes.") }
        let next = records.filter { $0.id != record.id }
        if !signedIn {
            guard let cache else { throw WeekError("Local storage is unavailable.") }
            try cache.save(next, for:"local")
            records = next
            return
        }
        guard let familyID, record.familyID == familyID else { throw WeekError("This entry is no longer accessible.") }
        let scope = epoch
        var args: [String:Any] = ["p_family_id":familyID,"p_id":record.id,"p_expected_revision":record.revision]
        args["p_operation_id"] = try operationID(args)
        _ = try await rpc("delete_record", args)
        guard scope == epoch else { return }
        records.removeAll { $0.id == record.id }
        await refresh()
    }
}

extension AppStore {
    var parentPhotoScope: ParentPhotoScope {
        ParentPhotoScope(ownerID: accountID, familyID: familyID, memberID: members.first { $0.id == accountID }?.memberID)
    }

    func parentPhoto(for ownerID: String) -> UIImage? {
        let id = ownerID == "co-parent" ? coParentID ?? ownerID : ownerID
        guard role == "parent" else { return nil }
        if signedIn {
            guard let member = members.first(where: { $0.id == id && $0.familyID == familyID && $0.role == "parent" }),
                  backend == nil || (member.hasAvatar == true && member.avatarRevision == parentPhotos[id]?.revision)
            else { return nil }
        } else if id != accountID { return nil }
        return parentPhotos[id]?.image
    }

    var ownPhotoRevision: String? { members.first(where: { $0.id == accountID })?.avatarRevision }

    var hasOwnParentPhoto: Bool {
        if signedIn, backend != nil { return members.first(where: { $0.id == accountID })?.hasAvatar == true }
        return parentPhoto(for: accountID) != nil
    }

    private func loadDeviceParentPhotos() {
        guard role == "parent" else { return }
        let ids = signedIn ? members.filter { $0.role == "parent" }.map(\.id) : [accountID]
        for id in ids {
            guard let bytes = try? ParentPhotoDisk.load(ownerID: id, familyID: familyID),
                  let image = UIImage(data: bytes) else { continue }
            parentPhotos[id] = ParentPhotoRendition(revision: nil, image: image)
        }
    }

    private func refreshParentPhotos() async {
        guard let backend, role == "parent", let familyID else { return }
        let scope = parentPhotoScope
        let visible = members.filter { $0.familyID == familyID && $0.role == "parent" && $0.hasAvatar == true }
        // A removed photo, changed revision or departed parent stops being displayed immediately.
        parentPhotos = parentPhotos.filter { id, rendition in
            visible.contains { $0.id == id && $0.avatarRevision == rendition.revision }
        }
        for member in visible {
            guard parentPhotos[member.id] == nil, let revision = member.avatarRevision,
                  let owner = UUID(uuidString: member.id), let version = UUID(uuidString: revision) else { continue }
            let path = "/storage/v1/object/authenticated/parent-avatars/\(owner.uuidString.lowercased())/\(version.uuidString.lowercased()).jpg"
            guard let bytes = try? await backend.request(path, for: scope.ownerID), bytes.count <= PhotoPreparation.avatarByteLimit,
                  let image = UIImage(data: bytes) else { continue }
            guard scope == parentPhotoScope, role == "parent",
                  members.contains(where: { $0.memberID == member.memberID && $0.hasAvatar == true && $0.avatarRevision == revision })
            else { return }
            parentPhotos[member.id] = ParentPhotoRendition(revision: revision, image: image)
        }
    }

    func setParentPhoto(_ jpeg: Data?, scope: ParentPhotoScope, operationID: UUID, expectedRevision: String?) async throws {
        guard scope == parentPhotoScope, role == "parent" else { throw PhotoFailure.sessionChanged }
        let image = jpeg.flatMap { UIImage(data: $0) }
        if let jpeg, image == nil || jpeg.count > PhotoPreparation.avatarByteLimit { throw PhotoFailure.invalid }
        var useDevice = !signedIn
        #if DEBUG && targetEnvironment(simulator)
        if backend == nil && DevelopmentFixture.joinedFamily == familyID && familyID != nil { useDevice = true }
        if useDevice, failPhotoReplacement, hasOwnParentPhoto, image != nil {
            failPhotoReplacement = false
            throw WeekError("The photo couldn’t be saved. Try again.")
        }
        #endif
        if useDevice {
            do { try ParentPhotoDisk.save(jpeg, ownerID: scope.ownerID, familyID: scope.familyID) }
            catch { throw WeekError("Couldn’t save the profile photo on this iPhone. Check the available storage and try again.") }
            parentPhotos[scope.ownerID] = image.map { ParentPhotoRendition(revision: nil, image: $0) }
            return
        }
        guard let backend, let familyID, scope.memberID != nil else { throw PhotoFailure.sessionChanged }
        struct Receipt: Decodable {
            let avatar_revision: String
            let has_avatar: Bool
        }
        let parameters: [String: Any] = [
            "family_id": familyID, "operation_id": operationID.uuidString.lowercased(),
            "expected_revision": expectedRevision as Any? ?? NSNull(), "jpeg_base64": jpeg?.base64EncodedString() as Any? ?? NSNull()
        ]
        let data = try JSONSerialization.data(withJSONObject: parameters)
        let response: Data
        do {
            response = try await backend.request("/functions/v1/parent-avatar", method: "POST", body: data, for: scope.ownerID)
        } catch let error as BackendError where [401, 403].contains(error.status) {
            if scope == parentPhotoScope { await refresh() }
            throw error
        }
        let receipt = try JSONDecoder().decode(Receipt.self, from: response)
        guard receipt.has_avatar == (jpeg != nil), UUID(uuidString: receipt.avatar_revision) != nil else {
            throw WeekError("Couldn’t confirm the profile photo. Try again.")
        }
        guard scope == parentPhotoScope, role == "parent",
              let memberIndex = members.firstIndex(where: { $0.id == scope.ownerID && $0.memberID == scope.memberID })
        else { throw PhotoFailure.sessionChanged }
        // Ignore any family snapshot that started before this confirmed write.
        lastApplied = refreshNumber + 1
        members[memberIndex].avatarRevision = receipt.avatar_revision
        members[memberIndex].hasAvatar = receipt.has_avatar
        parentPhotos[scope.ownerID] = image.map { ParentPhotoRendition(revision: receipt.avatar_revision, image: $0) }
        await refresh()
    }
}
