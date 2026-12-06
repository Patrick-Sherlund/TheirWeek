import Testing
@testable import TheirWeek

struct InitialRotationReviewTests {
    private let cycle = CustodyCycle(pattern: .twoTwoThree, anchor: "2026-11-28", zoneID: "America/Chicago",
                                     parentA: "patrick", parentB: "alexis", startsWithA: true,
                                     alternateChoiceA: true, blocks: [], startsAtFirstBlock: true)

    private func proposal(for child: String, review: String? = "shared", rotation: CustodyCycle? = nil,
                          family: String = "family") throws -> FamilyRecord {
        let rotation = rotation ?? cycle
        var record = FamilyRecord(kind: "proposal", payload: [
            "type": "cycle", "status": "pending", "child": child, "cycle": try rotation.encoded(),
            "start": rotation.anchor, "proposer": rotation.parentA, "baseRevision": "0"
        ])
        record.familyID = family
        record.id = child + "-plan"
        record.revision = 1
        record.custodySetupID = "original-batch"
        record.initialRotationReviewID = review
        return record
    }

    @Test func onlyServerScopedInitialPlansBecomeAReview() throws {
        let records = try [proposal(for: "Everett"), proposal(for: "Elijah"), proposal(for: "Other", review: nil),
                           proposal(for: "Elsewhere", family: "other-family")]
        let reviews = InitialRotationReview.groups(in: records, familyID: "family")
        let review = try #require(reviews.first)
        #expect(reviews.count == 1)
        #expect(review.childIDs == ["Elijah", "Everett"])
        #expect(review.recipientID == "alexis")
        #expect(review.proposerID == "patrick")
        #expect(review.expectedRevisions == ["Elijah-plan": 1, "Everett-plan": 1])
        #expect(!review.isApproved)
        #expect(review.cycle == cycle)
    }

    @Test func separateRotationsStaySeparateEvenWhenSavedInTheSameBatch() throws {
        var secondCycle = cycle
        secondCycle.startsWithA = false
        let records = try [proposal(for: "Everett", review: "one"), proposal(for: "Elijah", review: "two", rotation: secondCycle)]
        let reviews = InitialRotationReview.groups(in: records, familyID: "family")
        #expect(reviews.map(\.childIDs) == [["Everett"], ["Elijah"]])
        // A malformed common group cannot be presented as a shared rotation.
        var inconsistent = records
        inconsistent[1].initialRotationReviewID = "one"
        #expect(InitialRotationReview.groups(in: inconsistent, familyID: "family").isEmpty)
    }

    @Test func lostReplyRequiresEveryReviewedChildAndTheOriginalRotation() throws {
        let pending = try [proposal(for: "Everett"), proposal(for: "Elijah")]
        let review = try #require(InitialRotationReview.groups(in: pending, familyID: "family").first)
        var committed = pending.map { record in
            var record = record
            record.payload["status"] = "approved"
            record.revision += 1
            return record
        }
        #expect(review.confirmsApproval(in: committed))
        #expect(!review.confirmsApproval(in: [committed[0]]))
        #expect(!review.confirmsApproval(in: pending))
        let timeline = CustodyTimeline(records: committed, zone: cycle.days.calendar.timeZone)
        for child in review.childIDs {
            for delta in [0, 2, 14, 45, 180] {
                let anchor = try #require(cycle.days.date(cycle.anchor))
                let date = cycle.days.adding(delta, to: anchor)
                #expect(timeline.custody(on: date, child: child).overnightOwner == cycle.holder(on: date))
            }
        }
        committed[1].payload["child"] = "Another child"
        #expect(!review.confirmsApproval(in: committed))
    }
}
