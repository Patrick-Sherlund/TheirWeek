import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Testing
@testable import TheirWeek

struct UpdatePhotoTests {
    @Test("Distinct renditions respect size, rotate pixels, and strip source metadata", arguments: [96, 800, 3600])
    func prepare(width: Int) async throws {
        let height = width / 2
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let source = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        source.setFillColor(red: 1, green: 0.5, blue: 0.2, alpha: 1)
        source.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(source.makeImage())
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        let sink = try #require(CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let meta: [CFString: Any] = [kCGImagePropertyOrientation: 6, kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 42.1, kCGImagePropertyGPSLatitudeRef: "N"]]
        CGImageDestinationAddImage(sink, image, meta as CFDictionary)
        try #require(CGImageDestinationFinalize(sink))
        let prepared = try await PhotoPreparation.prepare(file: file)
        defer { prepared.discard() }
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(prepared.byteCount > 0 && prepared.byteCount <= PhotoPreparation.byteLimit)
        let expected: [String:String]
        switch width {
        case 96: expected = ["thumb": "full", "preview": "full", "full": "full"]
        case 800: expected = ["thumb": "thumb", "preview": "full", "full": "full"]
        default: expected = ["thumb": "thumb", "preview": "preview", "full": "full"]
        }
        #expect(prepared.variants == expected)
        let files = try FileManager.default.contentsOfDirectory(at: prepared.directory, includingPropertiesForKeys: [.fileSizeKey])
        #expect(Set(files.map(\.lastPathComponent)) == Set(expected.values.map { $0 + ".jpg" }))
        let physicalBytes = try files.reduce(0) { total, file in total + (try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
        #expect(prepared.byteCount == physicalBytes)
        for size in PhotoSize.allCases {
            let loaded = try #require(CGImageSourceCreateWithURL(prepared.file(size) as CFURL, nil))
            let properties = try #require(CGImageSourceCopyPropertiesAtIndex(loaded, 0, nil) as? [CFString: Any])
            let wide = try #require(properties[kCGImagePropertyPixelWidth] as? Int)
            let high = try #require(properties[kCGImagePropertyPixelHeight] as? Int)
            #expect(high == min(width, size.dimension))
            #expect(wide <= high / 2 + 1)
            #expect(properties[kCGImagePropertyGPSDictionary] == nil)
            #expect(properties[kCGImagePropertyExifDictionary] == nil)
        }
    }

    @Test("Removing a parent's access evicts all cached renditions for that membership")
    func removeCachedAccess() async throws {
        let cache = ParentPhotoCache.shared
        let member = UUID().uuidString, other = UUID().uuidString, family = UUID().uuidString
        let asset = UUID().uuidString
        let data = Data([1, 2, 3])
        for size in PhotoSize.allCases { await cache.store(data, member: member, family: family, asset: asset, size: size) }
        #expect(await cache.read(member: other, family: family, asset: asset, size: .full) == nil)
        #expect(await cache.read(member: member, family: family, asset: asset, size: .preview) == data)
        await cache.evict(member: member, family: family, keeping: [])
        for size in PhotoSize.allCases {
            #expect(await cache.read(member: member, family: family, asset: asset, size: size) == nil)
        }
    }

    @Test("The server attachment manifest resolves read paths and older records use distinct files")
    func decodeAttachmentVariants() throws {
        var wire: [String:Any] = ["id": UUID().uuidString, "family_id": UUID().uuidString, "kind": "school",
                                  "author": UUID().uuidString, "payload": ["assetID": UUID().uuidString], "revision": 1,
                                  "recipients": [], "created_at": "2026-11-23T12:00:00Z"]
        let decoder = JSONDecoder.familyDecoder()
        let legacy = try decoder.decode(FamilyRecord.self, from: JSONSerialization.data(withJSONObject: wire))
        #expect(legacy.variants == nil)
        #expect(PhotoSize.allCases.map { $0.physicalSize(in: legacy.variants) } == PhotoSize.allCases)
        wire["variants"] = ["thumb": "thumb", "preview": "full", "full": "full"]
        let shared = try decoder.decode(FamilyRecord.self, from: JSONSerialization.data(withJSONObject: wire))
        #expect(PhotoSize.preview.physicalSize(in: shared.variants) == .full)
        #expect(PhotoSize.thumb.physicalSize(in: shared.variants) == .thumb)
    }

    @Test("A local story serves its own image and a removed story cannot load it")
    @MainActor func localStoryAccess() async throws {
        let store = AppStore()
        try #require(!store.signedIn)
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        let picture = PreparedPicture(id: UUID().uuidString.lowercased(), directory: temporary, byteCount: 9)
        defer { picture.discard() }
        for size in PhotoSize.allCases { try Data([1, 2, 3]).write(to: picture.file(size)) }
        try await store.storePicture(picture)
        let record = FamilyRecord(kind: "story", payload: ["assetID": picture.id, "status": "published"])
        store.records.append(record)
        #expect(try await store.loadPicture(of: record, size: .preview) == Data([1, 2, 3]))
        store.records.removeAll { $0.id == record.id }
        store.removeLocalPicture(of: record)
        await #expect(throws: PhotoFailure.self) { try await store.loadPicture(of: record, size: .preview) }
    }

    #if DEBUG
    @Test("A legacy local photo preserves every rendition alias on upgrade and stays private at Welcome")
    @MainActor func localDeduplicatedPhoto() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let storage = try SnapshotStore(directory: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "TheirWeek.LegacyPhoto." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(WorkspaceChoice.onDevice.rawValue, forKey: WorkspaceChoice.key)
        let store = try AppStore(legacyDeviceFixture: storage, defaults: defaults)
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        let picture = PreparedPicture(id: UUID().uuidString.lowercased(), directory: temporary, byteCount: 4,
                                      variants: ["thumb": "thumb", "preview": "full", "full": "full"])
        defer { picture.discard() }
        try Data([1]).write(to: picture.file(.thumb))
        try Data([2, 3, 4]).write(to: picture.file(.full))
        let draft = FamilyRecord(kind: "story", payload: ["assetID": picture.id, "status": "published"])
        try await PendingUpdates.shared.submit(draft, picture: picture, store: store)
        let reopenedStorage = try SnapshotStore(directory: directory)
        let reopened = AppStore(workspaceDefaults: defaults, snapshotStorage: reopenedStorage)
        #expect(reopened.showsWelcome && reopened.records.isEmpty)
        await #expect(throws: WeekError.self) { try await reopened.remove(draft) }
        await #expect(throws: WeekError.self) { try await reopened.save(draft) }
        let preserved = try reopenedStorage.load("local", as: [FamilyRecord].self)
        let saved = try #require(preserved?.first { $0.id == draft.id })
        #expect(saved.variants == picture.variants)
        await #expect(throws: PhotoFailure.self) { try await reopened.loadPicture(of: saved, size: .preview) }
        #expect(try await store.loadPicture(of: saved, size: .thumb) == Data([1]))
        #expect(try await store.loadPicture(of: saved, size: .preview) == Data([2, 3, 4]))
        #expect(try await store.loadPicture(of: saved, size: .full) == Data([2, 3, 4]))
        try await store.remove(saved)
        store.removeLocalPicture(of: saved)
    }
    #endif

}

@MainActor private final class EventSyncSession: PendingWriteSession {
    var familyID: String? = UUID().uuidString.lowercased()
    var accountID = UUID().uuidString.lowercased()
    var memberID = UUID().uuidString.lowercased()
    var signedIn = true
    var online = false
    var presentationGeneration = 0
    var guests: [FamilyMember] = []
    var members: [FamilyMember] {
        guard let familyID else { return [] }
        return [FamilyMember(id: accountID, memberID: memberID, familyID: familyID, name: "Parent", role: "parent", familyName: "Home", zone: "UTC")] + guests
    }
    var sent: [FamilyRecord] = []
    var removed: [FamilyRecord] = []
    var nextError: Error?
    func save(_ record: FamilyRecord) async throws {
        if let nextError { self.nextError = nil; throw nextError }
        sent.append(record)
    }
    func remove(_ record: FamilyRecord) async throws { removed.append(record) }
    var capturedAudiences: [[String:String]] = []
    func saveQueuedStory(_ record: FamilyRecord, recipientMemberships: [String:String]) async throws {
        capturedAudiences.append(recipientMemberships)
        try await save(record)
    }

    var holdUploads = false
    var waitingUploads: [String:CheckedContinuation<Void, Never>] = [:]
    var peakUploads = 0
    func storePicture(_ picture: PreparedPicture) async throws {
        for size in PhotoSize.allCases {
            guard try Data(contentsOf: picture.file(size)) == Data([1, 2, 3]) else { throw PhotoFailure.invalid }
        }
        if holdUploads {
            await withCheckedContinuation { waitingUploads[picture.id] = $0; peakUploads = max(peakUploads, waitingUploads.count) }
        }
    }
    func finishUploads() {
        holdUploads = false
        let pending = waitingUploads.values
        waitingUploads.removeAll()
        for upload in pending { upload.resume() }
    }

}

struct PendingEventTests {
    private func picture() throws -> PreparedPicture {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        let picture = PreparedPicture(id: UUID().uuidString.lowercased(), directory: temp, byteCount: 9)
        for size in PhotoSize.allCases { try Data([1, 2, 3]).write(to: picture.file(size)) }
        return picture
    }

    @MainActor private func waitUntil(_ condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(3)
        while !condition() {
            guard clock.now < deadline else { throw WeekError("The queue did not reach the expected state.") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test("Restarted photo transfers retain one physical file and resolve all three sizes")
    @MainActor func restoreDeduplicatedPhoto() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let session = EventSyncSession()
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        let photo = PreparedPicture(id: UUID().uuidString.lowercased(), directory: temporary, byteCount: 3,
                                    variants: ["thumb": "full", "preview": "full", "full": "full"])
        defer { photo.discard() }
        try Data([1, 2, 3]).write(to: photo.file(.full))
        let post = FamilyRecord(kind: "school", payload: ["assetID": photo.id])
        try await PendingUpdates(root: path).submit(post, picture: photo, store: session)
        let reopened = PendingUpdates(root: path)
        let pending = try #require(reopened.entries(for: session).first)
        #expect(pending.bytes == 3 && pending.record.variants == photo.variants)
        let enumerator = try #require(FileManager.default.enumerator(at: path, includingPropertiesForKeys: nil))
        let jpegFiles = enumerator.compactMap { $0 as? URL }.filter { $0.pathExtension == "jpg" }
        #expect(jpegFiles.map(\.lastPathComponent) == ["full.jpg"])
        session.online = true
        await reopened.retryDue(store: session)
        #expect(session.sent.map(\.id) == [post.id])
        #expect(reopened.entries(for: session).isEmpty)
    }

    @Test("Hosted photo composers finish after durable staging, with at most two concurrent uploads across tabs")
    @MainActor func quickSubmissionAndBoundedUploads() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let queue = PendingUpdates(root: path)
        let session = EventSyncSession()
        session.online = true
        session.holdUploads = true
        defer { session.finishUploads(); queue.clear() }
        var accepted: [String] = []
        let submit = Task {
            for kind in ["story", "meal", "school"] {
                let photo = try picture()
                defer { photo.discard() }
                let post = FamilyRecord(kind: kind, payload: ["assetID": photo.id, "status": "published"])
                try await queue.submit(post, picture: photo, store: session)
                accepted.append(post.id)
            }
        }
        try await waitUntil { accepted.count == 3 && session.waitingUploads.count == 2 }
        try await submit.value
        #expect(session.sent.isEmpty)
        let restored = PendingUpdates(root: path).entries(for: session)
        #expect(Set(restored.map(\.id)) == Set(accepted))
        session.finishUploads()
        await queue.retryDue(store: session)
        #expect(session.peakUploads == 2)
        #expect(Set(session.sent.map(\.id)) == Set(accepted))
        #expect(session.sent.count == 3)
        #expect(session.capturedAudiences == [[:]])
        #expect(queue.entries(for: session).isEmpty)
    }

    @Test("Changed recipient membership requires explicit discard, including during an upload and at the server", arguments: [false, true])
    @MainActor func membershipChangeRequiresDiscard(serverRejects: Bool) async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let queue = PendingUpdates(root: path)
        let session = EventSyncSession()
        session.online = true
        session.holdUploads = true
        defer { session.finishUploads(); queue.clear() }
        let user = UUID().uuidString.lowercased()
        let family = try #require(session.familyID)
        let guest = FamilyMember(id: user, memberID: UUID().uuidString.lowercased(), familyID: family, name: "Guest", role: "viewer", familyName: "Home", zone: "UTC")
        session.guests = [guest]
        let photo = try picture()
        defer { photo.discard() }
        let post = FamilyRecord(kind: "story", payload: ["assetID": photo.id, "status": "published"], recipients: [user])
        let submit = Task { try await queue.submit(post, picture: photo, store: session) }
        try await waitUntil { session.waitingUploads.count == 1 }
        if serverRejects {
            session.nextError = BackendError(status: 409, message: "Story audience changed. Review recipients before publishing.")
        } else {
            session.guests = [FamilyMember(id: user, memberID: UUID().uuidString.lowercased(), familyID: family, name: guest.name, role: guest.role, familyName: guest.familyName, zone: guest.zone)]
        }
        session.finishUploads()
        try await submit.value
        await queue.retryDue(store: session)
        #expect(session.capturedAudiences == (serverRejects ? [[user:guest.memberID]] : []))
        let reopened = PendingUpdates(root: path)
        let entry = try #require(reopened.entries(for: session, kind: "story").first)
        #expect(entry.requiresDiscard == true && entry.nextRetry == nil)
        #expect(entry.failure?.contains("Discard") == true)
        session.guests = [guest]
        await reopened.retryDue(store: session, now: .distantFuture)
        #expect(session.sent.isEmpty)
        #expect(!reopened.canSend(entry))
        reopened.discard(entry, store: session)
        #expect(reopened.entries(for: session).isEmpty)
    }

    @Test("An offline photo retries from another tab after relaunch without uploading its prepared media twice")
    @MainActor func foregroundResumesDuePhoto() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let session = EventSyncSession()
        let photo = try picture()
        let post = FamilyRecord(kind: "meal", payload: ["assetID": photo.id, "foods": "Apple"])
        try await PendingUpdates(root: path).submit(post, picture: photo, store: session)
        photo.discard()
        let reopened = PendingUpdates(root: path)
        session.online = true
        session.nextError = URLError(.networkConnectionLost)
        await reopened.retryDue(store: session)
        let pending = try #require(reopened.entries(for: session, kind: "meal").first)
        let retry = try #require(pending.nextRetry)
        #expect(pending.mediaReady == true)
        session.holdUploads = true
        defer { session.finishUploads() }
        await reopened.retryDue(store: session, now: retry.addingTimeInterval(-1))
        #expect(session.sent.isEmpty)
        reopened.resumeDue(store: session, now: retry)
        try await waitUntil { session.sent.map(\.id) == [post.id] }
        #expect(session.waitingUploads.isEmpty)
        #expect(reopened.entries(for: session).isEmpty)
    }

    @Test("Event creation survives restart and is sent only by its original membership")
    @MainActor func recoverQueuedCreate() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let session = EventSyncSession()
        let item = FamilyRecord(kind: "event", payload: ["title": "School closure"])
        try await PendingUpdates(root: path).submit(item, picture: nil, store: session)
        #expect(session.sent.isEmpty)
        let queue = PendingUpdates(root: path)
        let entry = try #require(queue.entries(for: session, kind: "event").first)
        let member = session.memberID
        session.memberID = UUID().uuidString
        session.online = true
        #expect(queue.entries(for: session, kind: "event").isEmpty)
        await #expect(throws: PhotoFailure.self) { try await queue.send(entry, store: session) }
        session.memberID = member
        await queue.retryDue(store: session)
        await queue.retryDue(store: session)
        #expect(session.sent.map(\.id) == [item.id])
        #expect(session.sent.first?.familyID == session.familyID)
        #expect(queue.entries(for: session, kind: "event").isEmpty)
    }

    @Test("Reauthorization keeps active parent drafts and purges revoked memberships")
    @MainActor func enforceMembershipAfterLeaseExpiry() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let queue = PendingUpdates(root: path)
        let session = EventSyncSession()
        let event = FamilyRecord(kind: "event", payload: ["title": "Parent conference"])
        try await queue.submit(event, picture: nil, store: session)
        queue.retainAuthorized(session.members)
        #expect(queue.entries(for: session, kind: "event").count == 1)
        queue.retainAuthorized([])
        #expect(queue.entries(for: session, kind: "event").isEmpty)
    }

    @Test("Offline deletes retain their expected revision and never replace a pending edit")
    @MainActor func preserveEditAndDelete() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let queue = PendingUpdates(root: path)
        defer { queue.clear() }
        let session = EventSyncSession()
        var edited = FamilyRecord(kind: "event", payload: ["title": "Pickup at four"])
        edited.revision = 7
        try await queue.submit(edited, picture: nil, store: session)
        await #expect(throws: WeekError.self) { try await queue.submit(edited, picture: nil, store: session, deleting: true) }
        let first = try #require(queue.entries(for: session, kind: "event").first)
        queue.discard(first, store: session)
        session.online = true
        await #expect(throws: WeekError.self) { try await queue.send(first, store: session) }
        session.online = false
        try await queue.submit(edited, picture: nil, store: session, deleting: true)
        session.online = true
        await queue.retryDue(store: session)
        #expect(session.sent.isEmpty)
        #expect(session.removed.first?.revision == 7)
        #expect(session.removed.first?.id == edited.id)
    }

    @Test("Interrupted writes back off, while rejected revisions await the parent's decision")
    @MainActor func interruptedWrite() async throws {
        let session = EventSyncSession()
        session.online = true
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let queue = PendingUpdates(root: root)
        defer { queue.clear() }
        var item = FamilyRecord(kind: "event", payload: ["title": "Class trip"])
        item.revision = 3
        session.nextError = URLError(.networkConnectionLost)
        try await queue.submit(item, picture: nil, store: session)
        let first = try #require(queue.entries(for: session, kind: "event").first)
        let retry = try #require(first.nextRetry)
        await queue.retryDue(store: session, now: retry.addingTimeInterval(-1))
        #expect(session.sent.isEmpty)
        session.nextError = BackendError(status: 409, message: "This event changed")
        await queue.retryDue(store: session, now: retry)
        let rejected = try #require(queue.entries(for: session, kind: "event").first)
        #expect(rejected.failure == "This event changed")
        #expect(rejected.nextRetry == nil)
        await queue.retryDue(store: session, now: .distantFuture)
        #expect(session.sent.isEmpty)
        queue.discard(rejected, store: session)
        #expect(queue.entries(for: session, kind: "event").isEmpty)
    }
}

struct ParentAvatarPhotoTests {
    @Test("A departed author's byline uses a recorded given name and retains the original portrait identity")
    @MainActor func savedAuthorIdentity() {
        let store = AppStore()
        var record = FamilyRecord(kind: "meal", payload: ["authorName": "  Morgan Lee  "])
        #expect(store.updateAuthor(record) == "Family member")
        record.author = UUID().uuidString.lowercased()
        record.authorDisplayName = "Morgan Chen"
        #expect(store.updateAuthor(record) == "Family member")
        record.authorFirstName = "Morgan Lee"
        #expect(store.updateAuthor(record) == "Morgan Lee")
        #expect(store.updateAuthorID(record) == record.author)
        #expect(store.parentPhoto(for: record.author) == nil)
        #expect(store.caregiverDisplayName(for: nil, savedName: "  ") == nil)
    }

    static func source(reversed: Bool = false) throws -> URL {
        let colors = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let canvas = try #require(CGContext(data: nil, width: 600, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: colors, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        canvas.setFillColor(red: reversed ? 0 : 1, green: 0, blue: reversed ? 1 : 0, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: 300, height: 300))
        canvas.setFillColor(red: reversed ? 1 : 0, green: 0, blue: reversed ? 0 : 1, alpha: 1)
        canvas.fill(CGRect(x: 300, y: 0, width: 300, height: 300))
        canvas.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: 135, height: 300))
        canvas.fill(CGRect(x: 465, y: 0, width: 135, height: 300))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        let sink = try #require(CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let metadata: [CFString: Any] = [kCGImagePropertyOrientation: 6,
                                         kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 42.1, kCGImagePropertyGPSLatitudeRef: "N"]]
        CGImageDestinationAddImage(sink, try #require(canvas.makeImage()), metadata as CFDictionary)
        try #require(CGImageDestinationFinalize(sink))
        return file
    }

    @Test("A portrait honors camera orientation, center-crops, and strips location and EXIF")
    func privateSquareJPEG() async throws {
        let file = try Self.source()
        let jpeg = try await PhotoPreparation.prepareAvatar(file: file)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(jpeg.count <= PhotoPreparation.avatarByteLimit)
        let decoded = try #require(CGImageSourceCreateWithData(jpeg as CFData, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(decoded, 0, nil) as? [CFString: Any])
        #expect(props[kCGImagePropertyPixelWidth] as? Int == 256)
        #expect(props[kCGImagePropertyPixelHeight] as? Int == 256)
        #expect(props[kCGImagePropertyOrientation] == nil)
        #expect(props[kCGImagePropertyGPSDictionary] == nil && props[kCGImagePropertyExifDictionary] == nil)
        let image = try #require(CGImageSourceCreateImageAtIndex(decoded, 0, nil))
        #expect(image.colorSpace?.name == CGColorSpace.sRGB)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let pixels = try #require(CGContext(data: nil, width: 2, height: 4, bitsPerComponent: 8, bytesPerRow: 8,
                                            space: space,
                                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        pixels.draw(image, in: CGRect(x: 0, y: 0, width: 2, height: 4))
        let rgba = try #require(pixels.data).assumingMemoryBound(to: UInt8.self)
        #expect(rgba[0] > 230 && rgba[1] < 20 && rgba[2] < 20)
        #expect(rgba[24] < 20 && rgba[25] < 20 && rgba[26] > 230)
    }

    @Test("Device photo files are isolated and a failed replacement leaves the saved bytes intact")
    func devicePersistence() async throws {
        let owner = UUID().uuidString, family = UUID().uuidString
        let first = try await PhotoPreparation.prepareAvatar(file: Self.source())
        let second = try await PhotoPreparation.prepareAvatar(file: Self.source(reversed: true))
        let directory = URL.applicationSupportDirectory
            .appending(path: DevelopmentFixture.run.map { "Test-" + $0 } ?? "TheirWeek")
            .appending(path: "ParentPhotos").appending(path: family.lowercased())
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
            try? FileManager.default.removeItem(at: directory)
        }
        try ParentPhotoDisk.save(first, ownerID: owner, familyID: family)
        #expect(try ParentPhotoDisk.load(ownerID: owner, familyID: family) == first)
        #expect(try ParentPhotoDisk.load(ownerID: UUID().uuidString, familyID: family) == nil)
        #expect(try ParentPhotoDisk.load(ownerID: owner, familyID: nil) == nil)
        #expect(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        let file = directory.appending(path: owner.lowercased() + ".jpg")
        #if !targetEnvironment(simulator)
        let protection = try FileManager.default.attributesOfItem(atPath: file.path)[.protectionKey]
        let protectionName = (protection as? FileProtectionType)?.rawValue ?? (protection as? String)
        #expect(protectionName == FileProtectionType.complete.rawValue)
        #endif
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        #expect(throws: (any Error).self) { try ParentPhotoDisk.save(second, ownerID: owner, familyID: family) }
        #expect(try Data(contentsOf: file) == first)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
        try ParentPhotoDisk.save(second, ownerID: owner, familyID: family)
        #expect(try ParentPhotoDisk.load(ownerID: owner, familyID: family) == second)
        try ParentPhotoDisk.save(nil, ownerID: owner, familyID: family)
        try ParentPhotoDisk.save(nil, ownerID: owner, familyID: family)
        #expect(try ParentPhotoDisk.load(ownerID: owner, familyID: family) == nil)
    }
}
