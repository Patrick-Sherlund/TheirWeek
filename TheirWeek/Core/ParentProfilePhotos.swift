import UIKit

/// Device-only photos share the family's protected, backup-excluded Application Support convention.
/// Connected families read versioned objects from private Storage into session memory instead.
enum ParentPhotoDisk {
    private static func file(ownerID: String, familyID: String?) throws -> URL {
        guard let owner = UUID(uuidString: ownerID),
              familyID.map({ UUID(uuidString: $0) != nil }) ?? true else { throw PhotoFailure.sessionChanged }
        var directory = URL.applicationSupportDirectory
            .appending(path: DevelopmentFixture.run.map { "Test-" + $0 } ?? "TheirWeek", directoryHint: .isDirectory)
            .appending(path: "ParentPhotos", directoryHint: .isDirectory)
            .appending(path: familyID?.lowercased() ?? "device", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        return directory.appending(path: owner.uuidString.lowercased() + ".jpg")
    }

    static func load(ownerID: String, familyID: String?) throws -> Data? {
        let url = try file(ownerID: ownerID, familyID: familyID)
        do { return try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    static func save(_ jpeg: Data?, ownerID: String, familyID: String?) throws {
        let url = try file(ownerID: ownerID, familyID: familyID)
        if let jpeg {
            try jpeg.write(to: url, options: [.atomic, .completeFileProtection])
        } else {
            do { try FileManager.default.removeItem(at: url) }
            catch let error as CocoaError where error.code == .fileNoSuchFile { return }
        }
    }
}

struct ParentPhotoRendition {
    let revision: String?
    let image: UIImage
}

struct ParentPhotoScope: Hashable {
    let ownerID: String
    let familyID: String?
    let memberID: String?
}
