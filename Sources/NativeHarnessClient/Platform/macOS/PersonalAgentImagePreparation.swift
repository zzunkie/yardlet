import Foundation
import ImageIO
import UniformTypeIdentifiers

struct PersonalAgentImagePreparation: PersonalAgentFilePreparing {
    static let live = PersonalAgentImagePreparation()

    func prepare(_ file: URL, name: String, mimeType: String) async throws -> PersonalAgentPreparedFile {
        try await Task.detached(priority: .userInitiated) { try Self.prepared(file, name: name, mimeType: mimeType) }.value
    }

    static func prepared(_ file: URL, name: String, mimeType: String) throws -> PersonalAgentPreparedFile {
        var result = PersonalAgentPreparedFile(data: try Data(contentsOf: file), name: name, mimeType: mimeType)
        if PersonalAgentPictureRules.becomesJPEG(name: name, mimeType: mimeType) {
            guard let jpeg = draw(result.data, as: .jpeg, limit: nil) else { throw PersonalAgentFailure.filePreparation }
            result = .init(data: jpeg, name: PersonalAgentPictureRules.jpegName(of: name), mimeType: "image/jpeg")
        }
        let resizable: [String: UTType] = ["image/png": .png, "image/jpeg": .jpeg, "image/gif": .gif, "image/webp": .webP]
        guard let target = resizable[result.mimeType.lowercased()],
              let size = uprightSize(result.data),
              let side = PersonalAgentPictureRules.redrawnSide(width: size.width, height: size.height,
                                                               byteCount: result.data.count),
              let drawn = draw(result.data, as: target, limit: side) else { return result }
        return .init(data: drawn, name: result.name, mimeType: result.mimeType)
    }

    private static func uprightSize(_ data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        return (5...8).contains(orientation) ? (height, width) : (width, height)
    }

    private static func draw(_ data: Data, as type: UTType, limit: Int?) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let size = uprightSize(data),
              (CGImageDestinationCopyTypeIdentifiers() as? [String])?.contains(type.identifier) == true else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: limit ?? max(size.width, size.height)
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else { return nil }
        let properties: [CFString: Any] = type == .jpeg ? [kCGImageDestinationLossyCompressionQuality: 0.92] : [:]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}

enum PersonalAgentFileTypes {
    static func source(_ url: URL) -> PersonalAgentFileSource {
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
            ?? UTType(filenameExtension: url.pathExtension)
        return .init(url: url, declaredType: type?.preferredMIMEType)
    }
}
