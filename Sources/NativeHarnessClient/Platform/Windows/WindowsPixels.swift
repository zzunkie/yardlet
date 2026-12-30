import Foundation
import UWP
@preconcurrency import WindowsFoundation

struct WindowsPixels: Sendable {
    var bytes: [UInt8]
    let width: Int
    let height: Int

    nonisolated(nonsending) static func upright(_ picture: Data, longestSide: Int? = nil,
                                                size: (width: Int, height: Int)? = nil) async throws -> WindowsPixels? {
        guard !picture.isEmpty else { return nil }
        return try await upright(in: WindowsStreams.stream(picture), longestSide: longestSide, size: size)
    }

    nonisolated(nonsending) static func upright(in stream: any IRandomAccessStream, longestSide: Int? = nil,
                                                size: (width: Int, height: Int)? = nil) async throws -> WindowsPixels? {
        guard let decoder = try await BitmapDecoder.createAsync(stream)?.get() else { return nil }
        let transform = BitmapTransform()
        var width = Int(decoder.orientedPixelWidth), height = Int(decoder.orientedPixelHeight)
        var asked = size
        if let longestSide, max(width, height) > longestSide {
            let scale = Double(longestSide) / Double(max(width, height))
            asked = (max(1, Int((Double(width) * scale).rounded())), max(1, Int((Double(height) * scale).rounded())))
        }
        if let asked {
            let isTurned = width != Int(decoder.pixelWidth)
            (width, height) = asked
            transform.scaledWidth = UInt32(isTurned ? height : width)
            transform.scaledHeight = UInt32(isTurned ? width : height)
            transform.interpolationMode = .fant
        }
        guard let bytes = try await decoder.getPixelDataAsync(
            .bgra8, .premultiplied, transform, .respectExifOrientation, .colorManageToSRgb)?.get()?
            .detachPixelData() else { return nil }
        return bytes.count == width * height * 4 ? WindowsPixels(bytes: bytes, width: width, height: height) : nil
    }

    nonisolated(nonsending) func png() async throws -> Data? {
        let stream = WindowsComponents.memoryStream()
        defer { try? stream.close() }
        guard let encoder = try await BitmapEncoder.createAsync(BitmapEncoder.pngEncoderId, stream)?.get() else { return nil }
        try encoder.setPixelData(.bgra8, .premultiplied, UInt32(width), UInt32(height), 96, 96, bytes)
        try await encoder.flushAsync()?.get()
        return try await WindowsStreams.data(of: stream)
    }
}

extension ImageMarkPainter {
    @concurrent nonisolated static func saveCopy(of picture: Data, marks: [ImageMark]) async -> URL? {
        do {
            guard var pixels = try await WindowsPixels.upright(picture) else { return nil }
            ImageMarkPainter(width: pixels.width, height: pixels.height).paint(marks, into: &pixels.bytes)
            return try await pixels.png().map { try ComposerAttachmentIntake.storePastedImage($0) }
        } catch {
            return nil
        }
    }
}
