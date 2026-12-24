import Foundation
import UWP
@preconcurrency import WindowsFoundation

struct WindowsPixels: Sendable {
    var bytes: [UInt8]
    let width: Int
    let height: Int

    nonisolated(nonsending) static func upright(_ picture: Data) async throws -> WindowsPixels? {
        guard !picture.isEmpty else { return nil }
        return try await upright(in: WindowsStreams.stream(picture))
    }

    nonisolated(nonsending) static func upright(in stream: any IRandomAccessStream) async throws -> WindowsPixels? {
        guard let decoder = try await BitmapDecoder.createAsync(stream)?.get(),
              let bytes = try await decoder.getPixelDataAsync(
                .bgra8, .premultiplied, BitmapTransform(), .respectExifOrientation, .colorManageToSRgb)?.get()?
                .detachPixelData() else { return nil }
        let pixels = WindowsPixels(bytes: bytes, width: Int(decoder.orientedPixelWidth), height: Int(decoder.orientedPixelHeight))
        return bytes.count == pixels.width * pixels.height * 4 ? pixels : nil
    }

    nonisolated(nonsending) func png() async throws -> Data? {
        let stream = InMemoryRandomAccessStream()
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
