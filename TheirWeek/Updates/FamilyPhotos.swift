import Foundation
import SwiftUI
import PhotosUI
import CryptoKit

private enum PictureFiles {
    static let files = FileManager.default
    static var base: URL { files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("TheirWeekLocalPhotos", isDirectory: true) }
    static func folder(account: String, asset: String) throws -> URL {
        guard UUID(uuidString: asset) != nil else { throw PhotoFailure.invalid }
        let scope = SHA256.hash(data: Data(account.utf8)).map { String(format: "%02x", $0) }.joined()
        return base.appendingPathComponent(scope).appendingPathComponent(asset.lowercased())
    }
}

extension AppStore {
    func clearUpdatesMedia(preservePending: Bool = false) {
        if !preservePending { PendingUpdates.shared.clear() }
        Task { await ParentPhotoCache.shared.removeAll() }
        try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent("TheirWeekUploads"))
    }

    func storePicture(_ picture: PreparedPicture) async throws {
        let family = familyID
        let actor = accountID
        if let family {
            guard let backend, online else { throw PhotoFailure.onlineRequired }
            let reserve = try JSONSerialization.data(withJSONObject: ["p_family": family, "p_asset": picture.id, "p_bytes": picture.byteCount])
            _ = try await backend.request("/rest/v1/rpc/reserve_media", method: "POST", body: reserve)
            var uploadError: Error?
            for size in picture.physicalSizes {
                try Task.checkCancellation()
                guard accountID == actor, familyID == family else { throw PhotoFailure.sessionChanged }
                do {
                    try await backend.upload("/storage/v1/object/media-staging/\(family.lowercased())/\(picture.id)/\(size.rawValue).jpg", file: picture.file(size), contentType: "image/jpeg")
                } catch {
                    // An interrupted response can leave a complete immutable object in staging.
                    // The finalizer checks each physical object before returning success.
                    uploadError = error
                }
            }
            try Task.checkCancellation()
            guard accountID == actor, familyID == family else { throw PhotoFailure.sessionChanged }
            let finalize = try JSONSerialization.data(withJSONObject: ["family_id": family, "asset_id": picture.id, "variants": picture.variants])
            do { _ = try await backend.request("/functions/v1/finalize-media", method: "POST", body: finalize) }
            catch { throw uploadError ?? error }
            guard accountID == actor, familyID == family else { throw PhotoFailure.sessionChanged }
        } else {
            guard !signedIn else { throw PhotoFailure.sessionChanged }
            let dest = try PictureFiles.folder(account: actor, asset: picture.id)
            try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
            var options = URLResourceValues()
            options.isExcludedFromBackup = true
            var excludedFolder = dest
            try excludedFolder.setResourceValues(options)
            try picture.copyFiles(to: dest)
        }
    }

    func pruneUpdatesMedia() {
        guard role == "parent", let familyID,
              let member = members.first(where: { $0.id == accountID && $0.familyID == familyID }) else { return }
        let assets = Set(records.compactMap { $0.payload["assetID"]?.lowercased() })
        Task { await ParentPhotoCache.shared.evict(member: member.memberID, family: familyID, keeping: assets) }
    }

    func removeLocalPicture(of record: FamilyRecord) {
        guard familyID == nil, let asset = record.payload["assetID"],
              !records.contains(where: { $0.payload["assetID"] == asset }),
              let folder = try? PictureFiles.folder(account: accountID, asset: asset) else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    func loadPicture(of record: FamilyRecord, size: PhotoSize) async throws -> Data {
        let actor = accountID
        let family = familyID
        let revision = record.revision
        guard let asset = record.payload["assetID"], UUID(uuidString: asset) != nil else { throw PhotoFailure.unavailable }
        func visible() -> Bool {
            accountID == actor && familyID == family && records.contains { $0.id == record.id && $0.revision == revision && $0.payload["assetID"] == asset } && (role == "parent" || online)
        }
        guard visible() else { throw PhotoFailure.unavailable }
        let physical = size.physicalSize(in: record.variants)
        if let family {
            #if DEBUG && targetEnvironment(simulator)
            if DevelopmentFixture.joinedFamily == family, backend == nil {
                let size = CGSize(width: 160, height: 96)
                return UIGraphicsImageRenderer(size: size).jpegData(withCompressionQuality: 0.8) { context in
                    UIColor.systemIndigo.setFill()
                    context.fill(CGRect(origin: .zero, size: size))
                }
            }
            #endif
            guard let backend else { throw PhotoFailure.unavailable }
            let member = members.first { $0.id == actor && $0.familyID == family }
            let eligible = role == "parent" && lastChecked.map { AppStore.canReadCachedParent(checked: $0) } == true
            if eligible, let member,
               let cached = await ParentPhotoCache.shared.read(member: member.memberID, family: family, asset: asset.lowercased(), size: physical) {
                try Task.checkCancellation()
                guard visible() else { throw PhotoFailure.sessionChanged }
                return cached
            }
            let bytes = try await backend.request("/storage/v1/object/authenticated/family-media/\(family.lowercased())/\(asset.lowercased())/\(physical.rawValue).jpg")
            try Task.checkCancellation()
            guard visible() else { throw PhotoFailure.sessionChanged }
            if eligible, let member {
                await ParentPhotoCache.shared.store(bytes, member: member.memberID, family: family, asset: asset.lowercased(), size: physical)
                guard visible() else { throw PhotoFailure.sessionChanged }
            }
            return bytes
        }
        guard !signedIn else { throw PhotoFailure.sessionChanged }
        return try Data(contentsOf: PictureFiles.folder(account: actor, asset: asset).appendingPathComponent(physical.rawValue + ".jpg"))
    }
}

struct FamilyPicture: View {
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var phase
    let record: FamilyRecord
    let size: PhotoSize
    @State private var image: UIImage?
    @State private var imageKey: String?
    @State private var loadError = false
    @State private var retry = 0

    private var enabled: Bool {
        phase == .active && store.records.contains { $0.id == record.id && $0.revision == record.revision } && (store.role == "parent" || store.online)
    }
    private var loadKey: String {
        [store.familyID ?? "local", store.accountID, record.id, String(record.revision), size.rawValue, String(enabled), String(retry)].joined(separator: "|")
    }
    var body: some View {
        Group {
            if enabled, imageKey == loadKey, let image {
                Image(uiImage: image).resizable().scaledToFit()
                    .accessibilityLabel(record.payload["caption"].flatMap { $0.isEmpty ? nil : $0 } ?? "Shared photo")
            } else if enabled, loadError {
                Button("Retry photo", systemImage: "arrow.clockwise") { retry += 1 }
                    .font(.footnote).padding()
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 70).accessibilityLabel("Loading photo")
            }
        }
        .task(id: loadKey) {
            image = nil
            loadError = false
            guard enabled else { return }
            do {
                let bytes = try await store.loadPicture(of: record, size: size)
                try Task.checkCancellation()
                guard enabled, let decoded = UIImage(data: bytes) else { throw PhotoFailure.invalid }
                image = decoded
                imageKey = loadKey
            } catch { if !Task.isCancelled { loadError = true } }
        }
        .onDisappear { image = nil; imageKey = nil }
    }
}
