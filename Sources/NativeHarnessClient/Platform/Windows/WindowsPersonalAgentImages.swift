import Foundation
import UWP
@preconcurrency import WindowsFoundation

struct PersonalAgentImagePreparation: PersonalAgentFilePreparing {
    static let live = PersonalAgentImagePreparation()

    func prepare(_ file: URL, name: String, mimeType: String) async throws -> PersonalAgentPreparedFile {
        let data = try await Task.detached(priority: .userInitiated) { try Data(contentsOf: file) }.value
        var result = PersonalAgentPreparedFile(data: data, name: name, mimeType: mimeType)
        if PersonalAgentPictureRules.becomesJPEG(name: name, mimeType: mimeType) {
            guard let jpeg = await Self.redraw(data, as: .jpeg, side: nil) else { throw PersonalAgentFailure.filePreparation }
            result = .init(data: jpeg, name: PersonalAgentPictureRules.jpegName(of: name), mimeType: "image/jpeg")
        }
        guard let format = Format(rawValue: result.mimeType.lowercased()),
              let size = await Self.uprightSize(result.data),
              let side = PersonalAgentPictureRules.redrawnSide(width: size.width, height: size.height,
                                                               byteCount: result.data.count),
              let drawn = await Self.redraw(result.data, as: format, side: side) else { return result }
        return .init(data: drawn, name: result.name, mimeType: result.mimeType)
    }

    enum Format: String {
        case png = "image/png"
        case jpeg = "image/jpeg"
        case gif = "image/gif"

        fileprivate var encoder: Foundation.UUID {
            get throws {
                switch self {
                case .png: BitmapEncoder.pngEncoderId
                case .jpeg: BitmapEncoder.jpegEncoderId
                case .gif: BitmapEncoder.gifEncoderId
                }
            }
        }
    }

    static func uprightSize(_ data: Data) async -> (width: Int, height: Int)? {
        guard let decoder = try? await decoder(data) else { return nil }
        return (Int(decoder.orientedPixelWidth), Int(decoder.orientedPixelHeight))
    }

    static func redraw(_ data: Data, as format: Format, side: Int?) async -> Data? {
        do {
            guard let decoder = try await decoder(data) else { return nil }
            let width = Int(decoder.orientedPixelWidth), height = Int(decoder.orientedPixelHeight)
            guard width > 0, height > 0 else { return nil }
            let transform = BitmapTransform()
            if let side, max(width, height) > side {
                let scale = Double(side) / Double(max(width, height))
                transform.scaledWidth = UInt32(max(1, (Double(decoder.pixelWidth) * scale).rounded()))
                transform.scaledHeight = UInt32(max(1, (Double(decoder.pixelHeight) * scale).rounded()))
                transform.interpolationMode = .fant
            }
            guard let bitmap = try await decoder.getSoftwareBitmapAsync(
                .bgra8, format == .jpeg ? .ignore : .premultiplied, transform, .respectExifOrientation,
                .colorManageToSRgb)?.get() else { return nil }
            defer { try? bitmap.close() }
            let stream = WindowsComponents.memoryStream()
            defer { try? stream.close() }
            guard let encoder = try await BitmapEncoder.createAsync(format.encoder, stream)?.get() else { return nil }
            try encoder.setSoftwareBitmap(bitmap)
            try await encoder.flushAsync()?.get()
            return try await WindowsStreams.data(of: stream)
        } catch {
            return nil
        }
    }

    private static func decoder(_ data: Data) async throws -> BitmapDecoder? {
        data.isEmpty ? nil : try await BitmapDecoder.createAsync(WindowsStreams.stream(data))?.get()
    }
}
