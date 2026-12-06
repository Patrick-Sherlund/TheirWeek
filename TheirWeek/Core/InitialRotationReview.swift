import Foundation

/// One server-scoped decision, backed by a regular custody record for each reviewed child.
struct InitialRotationReview: Identifiable, Equatable {
    let id: String
    let familyID: String
    let childIDs: [String]
    let cycle: CustodyCycle
    let proposerID: String
    let recipientID: String
    let expectedRevisions: [String: Int]
    let isApproved: Bool

    var recordIDs: [String] { expectedRevisions.keys.sorted() }

    static func groups(in records: [FamilyRecord], familyID: String) -> [Self] {
        let tagged = records.filter { $0.familyID == familyID && $0.initialRotationReviewID != nil }
        let groups = Dictionary(grouping: tagged, by: \.initialRotationReviewID)
        return groups.compactMap { id, records in
            guard let id else { return nil }
            return Self(id: id, familyID: familyID, records: records)
        }.sorted { ($0.cycle.anchor, $0.id) < ($1.cycle.anchor, $1.id) }
    }

    private init?(id: String, familyID: String, records: [FamilyRecord]) {
        guard let first = records.first, let cycle = CustodyCycle.decode(first.payload),
              let status = first.payload["status"], status == "pending" || status == "approved" else { return nil }
        var children = Set<String>()
        var revisions = [String: Int]()
        for record in records {
            guard record.kind == "proposal", record.payload["type"] == "cycle",
                  record.payload["status"] == status, record.payload["proposer"] == cycle.parentA,
                  CustodyCycle.decode(record.payload) == cycle,
                  let child = record.payload["child"], !child.isEmpty, children.insert(child).inserted,
                  revisions.updateValue(record.revision, forKey: record.id) == nil else { return nil }
        }
        self.id = id
        self.familyID = familyID
        childIDs = children.sorted()
        self.cycle = cycle
        proposerID = cycle.parentA
        recipientID = cycle.parentB
        expectedRevisions = revisions
        isApproved = status == "approved"
    }

    /// Recover a lost reply only when the full set of terms the parent reviewed was committed.
    func confirmsApproval(in records: [FamilyRecord]) -> Bool {
        guard let receipt = Self.groups(in: records, familyID: familyID).first(where: { $0.id == id }),
              receipt.isApproved, receipt.cycle == cycle, receipt.childIDs == childIDs,
              receipt.recordIDs == recordIDs else { return false }
        return expectedRevisions.allSatisfy { key, revision in
            (receipt.expectedRevisions[key] ?? 0) > revision
        }
    }
}

extension AppStore {
    func requireIndividualScheduleRequest(_ proposal: FamilyRecord) throws {
        guard proposal.initialRotationReviewID == nil,
              !records.contains(where: { $0.id == proposal.id && $0.initialRotationReviewID != nil }) else {
            throw WeekError("Open the initial rotation review in Calendar to review the listed children together.")
        }
    }

    private var rotationReviewGroups: [InitialRotationReview] {
        guard signedIn, role == "parent", let familyID else { return [] }
        return InitialRotationReview.groups(in: records, familyID: familyID).filter {
            $0.proposerID == accountID || $0.recipientID == accountID
        }
    }

    var initialRotationReviews: [InitialRotationReview] {
        rotationReviewGroups.filter { !$0.isApproved }
    }

    func initialRotationReview(containingRecord id: String) -> InitialRotationReview? {
        rotationReviewGroups.first { $0.expectedRevisions[id] != nil }
    }
}
