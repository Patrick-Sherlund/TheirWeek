import Foundation
import SwiftData
import os

enum WeekPerformance {
    static let signposts = OSSignposter(subsystem: "app.theirweek.iphone", category: .pointsOfInterest)
}

struct FamilyRecord: Codable, Identifiable, Equatable {
    var id = UUID().uuidString.lowercased()
    var familyID = ""
    var kind: String
    var author = ""
    var authorDisplayName: String?
    var authorFirstName: String?
    var authorMembershipID: String?
    var payload: [String: String]
    var variants: [String:String]?
    var revision = 0
    var recipients: [String]
    var createdAt = Date()
    var publishedAt: Date?
    /// Set when a pending schedule request reaches its final outcome.
    var resolvedAt: Date?
    /// Server-issued provenance for child-specific schedules submitted in one setup.
    var custodySetupID: String?
    /// The server binds the reviewed children's initial rotations into one decision.
    var initialRotationReviewID: String?
    #if DEBUG && targetEnvironment(simulator)
    // Mirrors custody_setup_items for the two-parent simulator's on-disk family snapshot.
    var fixtureCustodyBatchID: String?
    #endif

    init(kind: String, payload: [String: String], recipients: [String] = []) {
        self.kind = kind
        self.payload = payload
        self.recipients = recipients
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, author, payload, revision, recipients, variants
        case familyID = "family_id", createdAt = "created_at", authorDisplayName = "author_display_name"
        case authorFirstName = "author_first_name", authorMembershipID = "author_membership_id", publishedAt = "published_at"
        case resolvedAt = "resolved_at", custodySetupID = "custody_setup_id"
        case initialRotationReviewID = "initial_rotation_review_id"
        #if DEBUG && targetEnvironment(simulator)
        case fixtureCustodyBatchID
        #endif
    }

    /// A lost submission reply may be recovered after the other parent has
    /// already decided the request. Match the original terms, actor and ID.
    func confirmsProposalWrite(_ attempted: FamilyRecord, by actorID: String) -> Bool {
        guard kind == "proposal", attempted.kind == kind, id == attempted.id,
              attempted.familyID.isEmpty || attempted.familyID == familyID,
              revision > attempted.revision else { return false }
        let submitting = attempted.payload["status"] == "pending"
        // Names are display snapshots. A rename between sending and retrying
        // does not change the original offer or its participants.
        var omitted = Set(submitting ? ["submittedAt", "recipient", "status", "caregiverNames"] : ["submittedAt", "recipient"])
        if attempted.payload["type"] == "overnight" {
            // Scoped validation may rebase submission and approval over unrelated family edits.
            omitted.insert("baseRevision")
        }
        guard attempted.payload.filter({ !omitted.contains($0.key) }) ==
                payload.filter({ !omitted.contains($0.key) }) else { return false }
        let sender = payload["proposer"] ?? author
        if submitting || attempted.payload["status"] == "withdrawn" { return sender == actorID }
        return payload["recipient"].map { $0 == actorID } ?? (sender != actorID)
    }
}

struct FamilyMember: Codable, Identifiable, Equatable {
    let id: String
    let memberID: String
    let familyID: String
    let name: String
    let role: String
    let familyName: String
    let zone: String
    var firstName: String? = nil
    var avatarRevision: String? = nil
    var hasAvatar: Bool? = nil
    var calendarOrganizer: String? = nil
    var organizerSage: Bool? = nil
    var isSetupOrganizer: Bool? = nil
    var organizerPlans: [String: OrganizerCalendarPlan]? = nil
    enum CodingKeys: String, CodingKey {
        case id = "user_id", memberID = "member_id", familyID = "family_id"
        case name = "display_name", role, familyName = "family_name", zone = "time_zone", firstName = "first_name"
        case avatarRevision = "avatar_revision", hasAvatar = "has_avatar"
        case calendarOrganizer = "calendar_organizer", organizerSage = "organizer_sage", organizerPlans = "organizer_plans"
        case isSetupOrganizer = "is_setup_organizer"
    }

    /// Legacy profiles used viewer-relative placeholders in the name field.
    static func recordedName(_ value: String?) -> String? {
        guard let name = value?.trimmed, let first = name.split(whereSeparator: \.isWhitespace).first,
              !["you", "me"].contains(first.lowercased()) else { return nil }
        return name
    }

    var displayName: String { configuredScheduleName ?? role.capitalized }

    func pickerName(in members: [FamilyMember]) -> String {
        let peers = members.filter {
            $0.familyID == familyID && $0.displayName.localizedCaseInsensitiveCompare(displayName) == .orderedSame
        }
        guard peers.count > 1 else { return displayName }
        let sameRole = peers.filter { $0.role == role }.sorted { $0.memberID < $1.memberID }
        guard sameRole.count > 1, let index = sameRole.firstIndex(where: { $0.memberID == memberID }) else {
            return "\(displayName) (\(role.capitalized))"
        }
        return "\(displayName) (\(role.capitalized) \(index + 1))"
    }

    /// Both devices read the same family membership, including its chosen Mom or Dad label.
    var scheduleName: String { configuredScheduleName ?? "Parent" }

    var configuredScheduleName: String? {
        PersonNameInput.givenName(firstName: firstName, legacyName: name)
    }
}

struct JoinRequest: Codable, Identifiable {
    let id: String
    var displayName: String?
    var firstName: String?
    var role: String?
    var phrase: String?
    var status: String
    var familyID: String?
    var memberID: String?
    enum CodingKeys: String, CodingKey {
        case id, displayName = "display_name", firstName = "first_name", role, phrase, status, familyID = "family_id", memberID = "member_id"
    }
}

struct WeekError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

extension JSONDecoder {
    static func familyDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let seconds = Date.ISO8601FormatStyle(includingFractionalSeconds: false)
        decoder.dateDecodingStrategy = .custom { value in
            let container = try value.singleValueContainer()
            if let number = try? container.decode(Double.self) {
                return Date(timeIntervalSinceReferenceDate: number)
            }
            let text = try container.decode(String.self)
            if let date = try? fractional.parse(text) { return date }
            if let date = try? seconds.parse(text) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid server date")
        }
        return decoder
    }
}

@Model
final class StoredSnapshot {
    @Attribute(.unique) var key: String
    var bytes: Data
    init(key: String, bytes: Data) { self.key = key; self.bytes = bytes }
}

@MainActor
final class SnapshotStore {
    private let container: ModelContainer
    private static var directory: URL {
        URL.applicationSupportDirectory
            .appendingPathComponent(DevelopmentFixture.run.map { "Test-"+$0 } ?? "TheirWeek", isDirectory: true)
    }
    // The keychain can survive uninstall. Only migrate a legacy login on its original installation.
    static var existsOnThisInstallation: Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent("family.store").path)
    }
    convenience init() throws { try self.init(directory: Self.directory) }

    init(directory: URL) throws {
        var directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        let config = ModelConfiguration(url: directory.appendingPathComponent("family.store"), cloudKitDatabase: .none)
        container = try ModelContainer(for: StoredSnapshot.self, configurations: config)
    }
    private func row(_ key: String) throws -> StoredSnapshot? {
        var query = FetchDescriptor<StoredSnapshot>(predicate: #Predicate { $0.key == key })
        query.fetchLimit = 1
        return try container.mainContext.fetch(query).first
    }
    func load<T: Decodable>(_ key: String, as: T.Type) throws -> T? {
        let trace = WeekPerformance.signposts
        let interval = trace.beginInterval("Local snapshot load", id: trace.makeSignpostID())
        defer { trace.endInterval("Local snapshot load", interval) }
        guard let data = try row(key)?.bytes else { return nil }
        return try JSONDecoder().decode(T.self, from: data)
    }
    func save<T: Encodable>(_ value: T, for key: String) throws {
        let data = try JSONEncoder().encode(value)
        if let record = try row(key) { record.bytes = data }
        else { container.mainContext.insert(StoredSnapshot(key: key, bytes: data)) }
        try container.mainContext.save()
    }
    func erase(_ key: String) throws {
        if let record = try row(key) { container.mainContext.delete(record); try container.mainContext.save() }
    }
}
