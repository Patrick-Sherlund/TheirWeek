import Foundation
import Observation
import CryptoKit

struct HomeRequestVersion {
    let id: String
    let fingerprint: String

    init(record: FamilyRecord) {
        id = record.id
        fingerprint = "proposal-" + String(record.revision)
    }

    init?(review: InitialRotationReview) {
        guard let terms = try? review.cycle.encoded() else { return nil }
        id = review.id
        let members = review.expectedRevisions.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }
        let parts = [terms, review.proposerID, review.recipientID] + review.childIDs.sorted() + members
        let digest = SHA256.hash(data: Data(parts.joined(separator: "\u{0}").utf8))
        fingerprint = "group-" + Data(digest).base64EncodedString()
    }
}

/// A receipt belongs to the recipient and family. Sibling records in an initial
/// rotation share one review, so opening either record reads the same request.
@MainActor @Observable
final class HomeRequestReads {
    private struct Receipt: Hashable {
        let recipient: String
        let family: String
        let request: String
        var key: String { "home.request.openedVersion." + family + "." + request }
    }

    private let preferences: (String) -> UserDefaults
    private var opened: [Receipt: String] = [:]

    init(preferences: @escaping (String) -> UserDefaults = AccountSetupPreferences.shared(for:)) {
        self.preferences = preferences
    }

    func hasOpened(recipient: String, family: String, offer: HomeRequestVersion) -> Bool {
        let receipt = Receipt(recipient: recipient, family: family, request: offer.id)
        return (opened[receipt] ?? preferences(recipient).string(forKey: receipt.key)) == offer.fingerprint
    }

    func markOpened(recipient: String, family: String, offer: HomeRequestVersion) {
        guard !hasOpened(recipient: recipient, family: family, offer: offer) else { return }
        let receipt = Receipt(recipient: recipient, family: family, request: offer.id)
        preferences(recipient).set(offer.fingerprint, forKey: receipt.key)
        opened[receipt] = offer.fingerprint
    }
}

extension AppStore {
    private func incomingHomeOffer(_ record: FamilyRecord) -> HomeRequestVersion? {
        guard signedIn, role == "parent", let familyID, record.familyID == familyID,
              record.kind == "proposal", record.payload["status"] == "pending" else { return nil }
        if record.initialRotationReviewID != nil {
            guard let review = initialRotationReview(containingRecord: record.id),
                  review.recipientID == accountID else { return nil }
            return HomeRequestVersion(review: review)
        }
        let direction = ScheduleRequestScope.direction(for: record, accountID: accountID,
                                                       parents: CalendarMonthParent.family(in: self))
        return direction.isIncoming ? HomeRequestVersion(record: record) : nil
    }

    func isHomeRequestUnread(_ record: FamilyRecord) -> Bool {
        guard let familyID, let offer = incomingHomeOffer(record) else { return false }
        return !homeRequestReads.hasOpened(recipient: accountID, family: familyID, offer: offer)
    }

    func markHomeRequestOpened(_ record: FamilyRecord) {
        guard let familyID, let offer = incomingHomeOffer(record) else { return }
        homeRequestReads.markOpened(recipient: accountID, family: familyID, offer: offer)
    }

    func markHomeRequestOpened(_ review: InitialRotationReview) {
        guard signedIn, role == "parent", familyID == review.familyID, review.recipientID == accountID,
              !review.isApproved, let offer = HomeRequestVersion(review: review) else { return }
        homeRequestReads.markOpened(recipient: accountID, family: review.familyID, offer: offer)
    }
}
