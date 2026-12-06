import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import CoreTransferable

enum PhotoFailure: LocalizedError {
    case invalid, tooLarge, unavailable, sessionChanged, onlineRequired
    var errorDescription: String? {
        switch self {
        case .invalid: "This picture couldn’t be opened. Try another photo."
        case .tooLarge: "This picture is too large to share. Try a different picture."
        case .unavailable: "This photo is no longer available."
        case .sessionChanged: "Family access changed. Reopen this screen to continue."
        case .onlineRequired: "Connect to the internet to share a picture."
        }
    }
}

enum PhotoSize: String, CaseIterable, Sendable {
    case thumb, preview, full
    var dimension: Int {
        switch self { case .thumb: 320; case .preview: 1280; case .full: 3072 }
    }
    var quality: CGFloat {
        switch self { case .thumb: 0.7; case .preview: 0.78; case .full: 0.85 }
    }
    static let identityVariants = Dictionary(uniqueKeysWithValues: allCases.map { ($0.rawValue, $0.rawValue) })

    func physicalSize(in variants: [String:String]?) -> PhotoSize {
        variants?[rawValue].flatMap(PhotoSize.init(rawValue:)) ?? self
    }

    static func variants(forSourceEdge edge: Int) -> [String:String] {
        var canonical: [Int:PhotoSize] = [:]
        var result: [String:String] = [:]
        // For equal output dimensions keep the highest-quality rendition.
        for size in [PhotoSize.full, .preview, .thumb] {
            let outputEdge = min(edge, size.dimension)
            let target = canonical[outputEdge] ?? size
            canonical[outputEdge] = target
            result[size.rawValue] = target.rawValue
        }
        return result
    }
}

struct ImportedPicture: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            do {
                try FileManager.default.copyItem(at: received.file, to: dest)
                try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: dest.path)
                try Task.checkCancellation()
                return ImportedPicture(url: dest)
            } catch {
                try? FileManager.default.removeItem(at: dest)
                throw error
            }
        }
    }
}

struct PreparedPicture: Sendable {
    let id: String
    let directory: URL
    var byteCount: Int
    var variants = PhotoSize.identityVariants
    var physicalSizes: [PhotoSize] { PhotoSize.allCases.filter { $0.physicalSize(in: variants) == $0 } }
    func file(_ size: PhotoSize) -> URL { directory.appendingPathComponent(size.physicalSize(in: variants).rawValue + ".jpg") }
    func copyFiles(to destination: URL) throws {
        for size in physicalSizes {
            let bytes = try Data(contentsOf: file(size), options: .mappedIfSafe)
            try bytes.write(to: destination.appendingPathComponent(size.rawValue + ".jpg"), options: [.atomic, .completeFileProtection])
        }
    }
    func discard() { try? FileManager.default.removeItem(at: directory) }
}

enum PhotoPreparation {
    static let byteLimit = 6 * 1024 * 1024
    static let avatarByteLimit = 96 * 1024

    /// Decode with orientation, center-crop to a square, and export only rendered pixels.
    static func prepareAvatar(file: URL) async throws -> Data {
        defer { try? FileManager.default.removeItem(at: file) }
        try Task.checkCancellation()
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 1024]
        guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let colors = CGColorSpace(name: CGColorSpace.sRGB) else { throw PhotoFailure.invalid }
        let side = min(thumbnail.width, thumbnail.height)
        let crop = CGRect(x: (thumbnail.width - side) / 2, y: (thumbnail.height - side) / 2, width: side, height: side)
        let edge = min(256, side)
        guard let square = thumbnail.cropping(to: crop),
              let canvas = CGContext(data: nil, width: edge, height: edge, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: colors, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw PhotoFailure.invalid }
        let bounds = CGRect(x: 0, y: 0, width: edge, height: edge)
        canvas.setFillColor(gray: 1, alpha: 1)
        canvas.fill(bounds)
        canvas.interpolationQuality = .high
        canvas.draw(square, in: bounds)
        guard let image = canvas.makeImage() else { throw PhotoFailure.invalid }
        for quality: CGFloat in [0.82, 0.70, 0.58] {
            let jpeg = try encodeJPEG(image, quality: quality)
            if jpeg.count <= avatarByteLimit { return jpeg }
        }
        throw PhotoFailure.tooLarge
    }
    static func prepare(file: URL) async throws -> PreparedPicture {
        let trace = WeekPerformance.signposts
        let interval = trace.beginInterval("Prepare photo", id: trace.makeSignpostID())
        defer {
            trace.endInterval("Prepare photo", interval)
            try? FileManager.default.removeItem(at: file)
        }
        guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString:Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, height > 0,
              let colors = CGColorSpace(name: CGColorSpace.sRGB) else { throw PhotoFailure.invalid }
        let id = UUID().uuidString.lowercased()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("TheirWeekUploads", isDirectory: true).appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        let edge = max(width, height)
        var result = PreparedPicture(id: id, directory: dir, byteCount: 0, variants: PhotoSize.variants(forSourceEdge: edge))
        do {
            for size in result.physicalSizes {
                try Task.checkCancellation()
                let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: min(edge, size.dimension)]
                guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                      let canvas = CGContext(data: nil, width: thumbnail.width, height: thumbnail.height, bitsPerComponent: 8, bytesPerRow: 0, space: colors, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
                else { throw PhotoFailure.invalid }
                let bounds = CGRect(x: 0, y: 0, width: thumbnail.width, height: thumbnail.height)
                canvas.setFillColor(gray: 1, alpha: 1)
                canvas.fill(bounds)
                canvas.draw(thumbnail, in: bounds)
                guard let image = canvas.makeImage() else { throw PhotoFailure.invalid }
                var encoded = false
                for reduction: CGFloat in [0, 0.12, 0.24] {
                    let jpeg = try encodeJPEG(image, quality: size.quality - reduction)
                    if result.byteCount + jpeg.count > byteLimit { continue }
                    try jpeg.write(to: result.file(size), options: [.atomic, .completeFileProtection])
                    result.byteCount += jpeg.count
                    encoded = true
                    break
                }
                guard encoded else { throw PhotoFailure.tooLarge }
            }
            trace.emitEvent("Photo bytes prepared", "Total bytes \(result.byteCount, privacy: .public)")
            return result
        } catch {
            result.discard()
            throw error
        }
    }

    private static func encodeJPEG(_ image: CGImage, quality: CGFloat) throws -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { throw PhotoFailure.invalid }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw PhotoFailure.invalid }
        return try strippingApplicationMetadata(data as Data)
    }

    // Image I/O may add an EXIF segment with dimensions even for a freshly rendered CGImage.
    // Work only on our encoder's JPEG and retain its color profile and compressed pixels.
    private static func strippingApplicationMetadata(_ jpeg: Data) throws -> Data {
        guard jpeg.count >= 4, jpeg[0] == 0xff, jpeg[1] == 0xd8 else { throw PhotoFailure.invalid }
        var output = Data(jpeg.prefix(2))
        var index = 2
        while index + 4 <= jpeg.count {
            guard jpeg[index] == 0xff else { throw PhotoFailure.invalid }
            let marker = jpeg[index + 1]
            if marker == 0xda {
                output.append(jpeg[index...])
                return output
            }
            let length = Int(jpeg[index + 2]) * 256 + Int(jpeg[index + 3])
            let end = index + 2 + length
            guard length >= 2, end <= jpeg.count else { throw PhotoFailure.invalid }
            if marker != 0xe1, marker != 0xed, marker != 0xfe {
                output.append(jpeg[index..<end])
            }
            index = end
        }
        throw PhotoFailure.invalid
    }

}
