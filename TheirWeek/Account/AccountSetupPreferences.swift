import Foundation

/// This device's entry choice is independent of the contents and setup step of either workspace.
enum WorkspaceChoice: String {
    case welcome, onDevice, account

    static let key = "workspace.choice"
    static func saved(in defaults: UserDefaults) -> Self? {
        defaults.string(forKey: key).flatMap(Self.init(rawValue:))
    }
    var allowsAccountRestoration: Bool { self == .account }
}

/// Each authenticated account resumes its own setup. Keep the installed device workspace's original keys.
enum AccountSetupPreferences {
    static var device: UserDefaults {
        DevelopmentFixture.run.flatMap { UserDefaults(suiteName: "TheirWeek.Test." + $0) } ?? .standard
    }

    static func shared(for user: String) -> UserDefaults {
        let prefix = DevelopmentFixture.run.map { "TheirWeek.Test." + $0 } ?? "TheirWeek." + (Bundle.main.object(forInfoDictionaryKey: "SupabaseHost") as? String ?? "")
        return UserDefaults(suiteName: prefix + ".Setup." + user) ?? .standard
    }

    static func migrateRestoredAccount(_ user: String) {
        let destination = shared(for: user)
        guard !destination.bool(forKey: "setup.initialized") else { return }
        for key in ["setup.finished", "setup.step", "setup.deferred", "setup.invitingCoParent",
                    "setup.familyAccountOpen", "setup.directScheduleSave", "settings.invitationConnecting"] {
            if let value = device.object(forKey: key) { destination.set(value, forKey: key) }
        }
        if device.bool(forKey: "settings.invitationConnecting") {
            destination.set(true, forKey: "settings.returnToInvitation")
        }
        if hasProgress(in: device) { destination.set(true, forKey: "setup.started") }
        destination.set(true, forKey: "setup.initialized")
    }

    static func beginAccount(_ user: String, carryingContact: Bool) {
        let destination = shared(for: user)
        destination.set(true, forKey: "setup.initialized")
        guard carryingContact else { return }
        if device.bool(forKey: "settings.invitationConnecting") {
            destination.set(true, forKey: "setup.finished")
            destination.set(true, forKey: "settings.invitationConnecting")
            destination.set(true, forKey: "settings.returnToInvitation")
            device.removeObject(forKey: "settings.invitationConnecting")
        } else if device.bool(forKey: "setup.familyAccountOpen") {
            destination.set(true, forKey: "setup.started")
            destination.set(false, forKey: "setup.finished")
            destination.set(1, forKey: "setup.step")
            destination.set(true, forKey: "setup.familyAccountOpen")
            destination.set(true, forKey: "setup.invitingCoParent")
            destination.set(true, forKey: "setup.returnToInvitation")
            device.removeObject(forKey: "setup.familyAccountOpen")
        }
    }

    static func hasProgress(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: "setup.started") || defaults.bool(forKey: "setup.finished") ||
        defaults.integer(forKey: "setup.step") > 0 || defaults.bool(forKey: "setup.invitingCoParent") ||
        defaults.bool(forKey: "setup.directScheduleSave")
    }
}

/// Only an actual organizer schedule save arms this offer. Older completed
/// installations have no entry. The membership distinguishes a later rejoin.
struct OrganizerSetupOffer: Hashable, Identifiable {
    let account: String
    let family: String
    let membership: String
    var id: Self { self }
    private var key: String { "setup.calendarOffer." + family + "." + membership }
    enum State: String { case scheduleSaved, pending, shown, suppressed }
    var state: State? { AccountSetupPreferences.shared(for: account).string(forKey: key).flatMap(State.init(rawValue:)) }

    var completed: Bool { state == .pending || state == .shown || state == .suppressed }

    func scheduleSaved() {
        if state == nil { set(.scheduleSaved) }
    }

    func complete() {
        if state == .scheduleSaved { set(.pending) }
    }

    func skipSchedule() {
        if state == .scheduleSaved { AccountSetupPreferences.shared(for: account).removeObject(forKey: key) }
    }

    func resolve(shown: Bool) {
        if state == .pending { set(shown ? .shown : .suppressed) }
    }

    private func set(_ state: State) {
        AccountSetupPreferences.shared(for: account).set(state.rawValue, forKey: key)
    }
}

extension AppStore {
    var organizerOffer: OrganizerSetupOffer? {
        guard signedIn, role == "parent", let familyID,
              let member = members.first(where: { $0.familyID == familyID && $0.id == accountID }) else { return nil }
        return OrganizerSetupOffer(account: accountID, family: familyID, membership: member.memberID)
    }
}
