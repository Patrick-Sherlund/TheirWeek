import Foundation
import CryptoKit

/// A parent can retain a limited working set on disk while the app's membership lease is valid.
actor ParentPhotoCache {
    static let shared = ParentPhotoCache()
    static let maximumBytes = 100 * 1024 * 1024
    static var root: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("TheirWeekParentImages", isDirectory: true)
    }
    private func file(member: String, family: String, asset: String, size: PhotoSize) -> URL {
        let scope = SHA256.hash(data: Data((member + "|" + family).utf8)).map { String(format: "%02x", $0) }.joined()
        return Self.root.appendingPathComponent(scope).appendingPathComponent(asset + "." + size.rawValue + ".jpg")
    }
    func read(member: String, family: String, asset: String, size: PhotoSize) -> Data? {
        let url = file(member: member, family: family, asset: asset, size: size)
        guard let bytes = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: url.path)
        return bytes
    }
    func store(_ bytes: Data, member: String, family: String, asset: String, size: PhotoSize) {
        let url = file(member: member, family: family, asset: asset, size: size)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
            try bytes.write(to: url, options: [.atomic, .completeFileProtection])
            trim()
        } catch { /* The remote object remains available if the cache is full or protected. */ }
    }
    func evict(member: String, family: String, keeping assets: Set<String>) {
        let scope = file(member: member, family: family, asset: "", size: .thumb).deletingLastPathComponent()
        guard let files = try? FileManager.default.contentsOfDirectory(at: scope, includingPropertiesForKeys: nil) else { return }
        for url in files {
            let id = String(url.lastPathComponent.prefix(while: { $0 != "." }))
            if !assets.contains(id) { try? FileManager.default.removeItem(at: url) }
        }
    }
    func removeAll() { try? FileManager.default.removeItem(at: Self.root) }
    private func trim() {
        let fields: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        guard let listing = FileManager.default.enumerator(at: Self.root, includingPropertiesForKeys: fields) else { return }
        var files = [(url: URL, bytes: Int, accessed: Date)]()
        var bytes = 0
        for case let url as URL in listing {
            guard let values = try? url.resourceValues(forKeys: Set(fields)), values.isRegularFile == true,
                  let length = values.fileSize else { continue }
            files.append((url, length, values.contentModificationDate ?? .distantPast))
            bytes += length
        }
        guard bytes > Self.maximumBytes else { return }
        for item in files.sorted(by: { $0.accessed < $1.accessed }) {
            do { try FileManager.default.removeItem(at: item.url); bytes -= item.bytes } catch { continue }
            if bytes <= Self.maximumBytes { break }
        }
    }
}
