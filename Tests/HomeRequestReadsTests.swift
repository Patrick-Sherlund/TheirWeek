import Foundation
import Testing
@testable import TheirWeek

@MainActor struct HomeRequestReadsTests {
    private func proposal(_ id: String, revision: Int) -> FamilyRecord {
        var record = FamilyRecord(kind: "proposal", payload: [:])
        record.id = id
        record.revision = revision
        return record
    }

    @Test func currentTermsSurviveRelaunchButACounterIsUnreadForItsRecipient() {
        let suite = "HomeRequestReadsTests." + UUID().uuidString
        let preferences: (String) -> UserDefaults = { UserDefaults(suiteName: suite + $0)! }
        defer {
            for account in ["sender", "recipient"] {
                preferences(account).removePersistentDomain(forName: suite + account)
            }
        }
        let first = HomeRequestVersion(record: proposal("review", revision: 1))
        let counter = HomeRequestVersion(record: proposal("review", revision: 2))
        let revised = HomeRequestVersion(record: proposal("review", revision: 3))
        preferences("recipient").set(true, forKey: "home.request.opened.family-a.review")
        let firstLaunch = HomeRequestReads(preferences: preferences)
        #expect(!firstLaunch.hasOpened(recipient: "recipient", family: "family-a", offer: first))
        firstLaunch.markOpened(recipient: "recipient", family: "family-a", offer: first)
        firstLaunch.markOpened(recipient: "recipient", family: "family-a", offer: first)
        let relaunched = HomeRequestReads(preferences: preferences)
        #expect(relaunched.hasOpened(recipient: "recipient", family: "family-a", offer: first))
        #expect(!relaunched.hasOpened(recipient: "sender", family: "family-a", offer: first))
        #expect(!relaunched.hasOpened(recipient: "recipient", family: "family-b", offer: first))
        #expect(!relaunched.hasOpened(recipient: "sender", family: "family-a", offer: counter))
        relaunched.markOpened(recipient: "sender", family: "family-a", offer: counter)
        #expect(!relaunched.hasOpened(recipient: "recipient", family: "family-a", offer: revised))
        relaunched.markOpened(recipient: "recipient", family: "family-a", offer: revised)
        #expect(HomeRequestReads(preferences: preferences).hasOpened(recipient: "recipient", family: "family-a", offer: revised))
    }

    @Test func groupedReadCoversExactlyTheDisplayedMembersAndTerms() throws {
        var cycle = CustodyCycle(pattern: .twoTwoThree, anchor: "2026-11-28", zoneID: "America/Chicago",
                                 parentA: "p", parentB: "a", startsWithA: true, alternateChoiceA: false,
                                 blocks: [], handoffMinute: 540)
        func version(_ children: [(String, Int)]) throws -> HomeRequestVersion {
            let encoded = try cycle.encoded()
            let records = children.map { id, revision in
                var record = proposal("plan-" + id, revision: revision)
                record.familyID = "family"
                record.initialRotationReviewID = "shared"
                record.payload = ["type": "cycle", "status": "pending", "child": id, "proposer": "p", "cycle": encoded]
                return record
            }
            let review = try #require(InitialRotationReview.groups(in: records, familyID: "family").first)
            return try #require(HomeRequestVersion(review: review))
        }
        let first = try version([("c1", 1), ("c2", 1)])
        #expect(try version([("c2", 1), ("c1", 1)]).fingerprint == first.fingerprint)
        #expect(try version([("c1", 1), ("c2", 2)]).fingerprint != first.fingerprint)
        #expect(try version([("c1", 1), ("c3", 1)]).fingerprint != first.fingerprint)
        cycle.handoffMinute = 600
        #expect(try version([("c1", 1), ("c2", 1)]).fingerprint != first.fingerprint)
    }
}
